-- ==========================================================================
-- MIGRATION 052: FRETE POR DISTÂNCIA + OBSERVAÇÕES DO ITEM
-- --------------------------------------------------------------------------
-- 1) criar_pedido deixa de forçar taxa fixa de R$ 10,00: em entrega, só
--    aceita as faixas oficiais por distância (10/15/20/25/30), cotadas no
--    servidor pela Cloudflare Function /api/frete (raio de até 20 km da
--    loja; acima disso o checkout bloqueia a entrega). Retirada = R$ 0,00.
--    Ressalva conhecida: quem chamar o RPC diretamente ainda pode escolher
--    uma faixa menor que a do endereço real; fechar isso exige cotação
--    assinada/consumível no banco (próximo passo, fora desta migration).
-- 2) Observações livres do modal do produto (personalizacoes.observacoes)
--    viram snapshot em pedido_item_personalizacoes (briefing/admin/KDS).
-- 3) Admin sem trava de distância/faixa (decisão do Narjan): o pedido manual
--    do portal admin (criar_encomenda_admin -> nucleo_criar_encomenda ->
--    validar_modalidade_frete, caminho autenticado e separado da vitrine)
--    aceita QUALQUER endereço de entrega (ex.: Cabedelo, acima de 20 km) e
--    taxa livre/editável, fora das faixas da loja. A cotação no admin usa a
--    mesma /api/frete só como sugestão; acima de 20 km ou sem cotação, o
--    administrador define a taxa manualmente. Ajuste em
--    validar_modalidade_frete: taxa informada é respeitada como digitada
--    (inclusive fora das faixas e R$ 0,00); antes, taxa 0 em entrega virava
--    silenciosamente a taxa padrão da operação (R$ 15,00), divergindo do
--    total exibido. Frete R$ 0,00 em entrega segue restrito a admin
--    (governança existente de frete grátis). Taxa NULL mantém o padrão.
-- Base: criar_pedido idêntica à da migration 043, só com os pontos 1 e 2;
-- validar_modalidade_frete idêntica à da migration 012, só com o ponto 3.
-- ==========================================================================

CREATE OR REPLACE FUNCTION public.criar_pedido(
  p_itens JSONB,
  p_data_entrega DATE,
  p_pagamento TEXT,
  p_endereco_entrega TEXT,
  p_telefone_cliente TEXT,
  p_nome_cliente TEXT,
  p_taxa_entrega NUMERIC DEFAULT 0,
  p_email_cliente TEXT DEFAULT NULL,
  p_modalidade TEXT DEFAULT 'entrega'
)
RETURNS JSON AS $$
DECLARE
  v_cliente_id UUID := auth.uid();
  v_user_profile RECORD;
  v_item RECORD;
  v_prod_id BIGINT;
  v_qtd INTEGER;
  v_prod RECORD;
  v_disponivel INTEGER;
  v_total DECIMAL(10,2) := 0;
  v_taxa DECIMAL(10,2) := 0;
  v_nomes_itens TEXT[] := ARRAY[]::TEXT[];
  v_itens_json_canonical JSONB := '[]'::JSONB;
  v_pedido_id BIGINT;
  v_checkout_token UUID;
  v_expires_at TIMESTAMPTZ;
  v_nome_final TEXT;
  v_email_final TEXT;
  v_telefone_final TEXT;
  v_fone_limpo TEXT;
  v_fone_normalizado TEXT;
  v_pedido_item_id BIGINT;
  v_opcao JSONB;
  v_opcao_nome TEXT;
  v_preco_opcao_real NUMERIC(10,2);
  v_tipo_opcao TEXT;
  v_adicionais_item NUMERIC(10,2);
  v_cfg public.configuracoes_operacao;
  v_produto_ids BIGINT[];
  v_linha RECORD;
  v_opt_rec RECORD;
  v_pts_prod NUMERIC(6,2);
  v_opcoes_canon JSONB;
  v_reserva JSON;
  v_valida_pz JSONB;
  v_briefing_status VARCHAR(30);
  v_campo RECORD;
  v_val_pz JSONB;
  v_pz_id BIGINT;
  v_arq JSONB;
BEGIN
  -- 1. Identificação do Cliente (Usuário Autenticado ou Visitante Convidado)
  IF v_cliente_id IS NOT NULL THEN
    SELECT * INTO v_user_profile
    FROM public.profiles
    WHERE id = v_cliente_id AND ativo = true;

    IF NOT FOUND THEN
      RETURN json_build_object('success', false, 'error', 'Sua conta de usuário está inativa ou não foi encontrada.');
    END IF;

    v_nome_final := COALESCE(NULLIF(trim(p_nome_cliente), ''), v_user_profile.nome);
    v_email_final := COALESCE(v_user_profile.email, NULLIF(trim(p_email_cliente), ''), 'cliente@lunocadoceria.com.br');
    v_telefone_final := COALESCE(NULLIF(trim(p_telefone_cliente), ''), v_user_profile.telefone);
  ELSE
    -- Guest Checkout (compra como visitante sem necessidade de senha prévia)
    v_nome_final := trim(COALESCE(p_nome_cliente, ''));
    v_telefone_final := trim(COALESCE(p_telefone_cliente, ''));
    v_email_final := COALESCE(NULLIF(trim(p_email_cliente), ''), 'visitante@lunocadoceria.com.br');

    IF length(v_nome_final) < 2 THEN
      RETURN json_build_object('success', false, 'error', 'Por favor, informe seu nome completo para a encomenda.');
    END IF;

    v_fone_limpo := regexp_replace(v_telefone_final, '\D', '', 'g');
    IF length(v_fone_limpo) < 10 THEN
      RETURN json_build_object('success', false, 'error', 'Por favor, informe um WhatsApp válido com DDD para acompanhar o pedido.');
    END IF;

    IF length(v_fone_limpo) IN (10, 11) THEN
      v_fone_normalizado := '55' || v_fone_limpo;
    ELSE
      v_fone_normalizado := v_fone_limpo;
    END IF;

    PERFORM pg_advisory_xact_lock(hashtext('guest_checkout_' || v_fone_normalizado));

    -- Rate limit estrito de no máximo 3 pedidos pendentes recentes nos últimos 15 min
    IF (
      SELECT COUNT(*)
      FROM public.pedidos
      WHERE (
        regexp_replace(COALESCE(telefone_cliente, ''), '\D', '', 'g') IN (v_fone_limpo, v_fone_normalizado)
        OR (
          p_endereco_entrega IS NOT NULL 
          AND p_endereco_entrega <> '' 
          AND lower(p_endereco_entrega) NOT LIKE '%retirada%'
          AND endereco_entrega = p_endereco_entrega
        )
      )
        AND status = 'Pendente'
        AND created_at >= (NOW() - INTERVAL '15 minutes')
    ) >= 3 THEN
      RETURN json_build_object(
        'success', false,
        'error', 'Limite de pedidos pendentes atingido para este telefone/endereço (máx. 3 nos últimos 15 min). Aguarde alguns minutos.'
      );
    END IF;
  END IF;

  -- 2. Validações de entrada
  IF p_itens IS NULL OR jsonb_typeof(p_itens) <> 'array' OR jsonb_array_length(p_itens) = 0 THEN
    RETURN json_build_object('success', false, 'error', 'Sua sacola está vazia.');
  END IF;

  IF p_data_entrega IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'Data de entrega/retirada é obrigatória.');
  END IF;

  IF p_pagamento NOT IN ('pix', 'cartao') THEN
    RETURN json_build_object('success', false, 'error', 'Forma de pagamento inválida.');
  END IF;

  -- 3. Tolerância de pagamento PIX/cartão: única fonte da verdade = configuracoes_operacao.hold_pix_loja_minutos
  v_cfg := public.obter_config_operacao();
  v_expires_at := NOW() + make_interval(mins => GREATEST(1, COALESCE(v_cfg.hold_pix_loja_minutos, 30)));

  -- 4. ORDEM GLOBAL DE LOCKS (pedido ainda não existe): produtos em id ASC, numa única consulta
  SELECT array_agg(DISTINCT pid ORDER BY pid)
  INTO v_produto_ids
  FROM (
    SELECT (it->>'id')::BIGINT AS pid
    FROM jsonb_array_elements(p_itens) it
    WHERE (it->>'id') IS NOT NULL AND (it->>'id') ~ '^\d+$'
  ) ids;

  IF v_produto_ids IS NULL OR array_length(v_produto_ids, 1) IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'Nenhum item válido informado.');
  END IF;

  PERFORM 1 FROM public.produtos WHERE id = ANY(v_produto_ids) ORDER BY id FOR UPDATE;

  -- 4.1 Validação AGREGADA por produto (disponibilidade e anti-hoarding sobre a soma de todas as linhas)
  FOR v_item IN
    SELECT
      (it->>'id')::BIGINT AS produto_id,
      SUM(GREATEST(1, COALESCE((it->>'quantidade')::INTEGER, 1)))::INTEGER AS quantidade
    FROM jsonb_array_elements(p_itens) it
    WHERE (it->>'id') IS NOT NULL AND (it->>'id') ~ '^\d+$'
    GROUP BY (it->>'id')::BIGINT
    ORDER BY (it->>'id')::BIGINT
  LOOP
    v_prod_id := v_item.produto_id;
    v_qtd := v_item.quantidade;

    IF v_cliente_id IS NULL AND v_qtd > 50 THEN
      RETURN json_build_object(
        'success', false,
        'error', 'Quantidade máxima por item para checkout rápido sem cadastro é de 50 unidades. Para encomendas maiores, acesse sua conta ou entre em contato.'
      );
    END IF;

    SELECT id, nome, preco, ativo, opcoes, estoque_fisico, estoque_reservado, controlar_estoque
    INTO v_prod
    FROM public.produtos
    WHERE id = v_prod_id;

    IF NOT FOUND OR v_prod.ativo = false THEN
      RETURN json_build_object('success', false, 'error', 'Um dos produtos selecionados não está mais disponível.');
    END IF;

    IF v_prod.controlar_estoque IS NOT FALSE THEN
      v_disponivel := GREATEST(0, COALESCE(v_prod.estoque_fisico, 0) - COALESCE(v_prod.estoque_reservado, 0));
      IF v_disponivel < v_qtd THEN
        RETURN json_build_object(
          'success', false,
          'code', 'INSUFFICIENT_STOCK',
          'error', 'Estoque esgotado ou insuficiente para "' || v_prod.nome || '". Disponível no momento: apenas ' || v_disponivel || ' unidade(s).'
        );
      END IF;
    END IF;

    v_nomes_itens := array_append(v_nomes_itens, v_qtd || 'x ' || v_prod.nome);
  END LOOP;

  -- 4.2 Validação POR LINHA (cada linha configurada é uma unidade lógica: produto + opções + personalizações)
  FOR v_linha IN
    SELECT
      ord,
      (it->>'id')::BIGINT AS produto_id,
      GREATEST(1, COALESCE((it->>'quantidade')::INTEGER, 1)) AS quantidade,
      CASE WHEN jsonb_typeof(it->'opcoes') = 'array' THEN it->'opcoes' ELSE '[]'::jsonb END AS opcoes,
      CASE WHEN jsonb_typeof(it->'personalizacoes') = 'object' THEN it->'personalizacoes' ELSE '{}'::jsonb END AS personalizacoes
    FROM jsonb_array_elements(p_itens) WITH ORDINALITY AS t(it, ord)
    WHERE (it->>'id') IS NOT NULL AND (it->>'id') ~ '^\d+$'
    ORDER BY ord
  LOOP
    SELECT id, nome, preco, opcoes, requer_aprovacao_personalizacao INTO v_prod FROM public.produtos WHERE id = v_linha.produto_id;
    v_adicionais_item := 0.00;
    v_opcoes_canon := '[]'::jsonb;

    FOR v_opcao IN SELECT opt.value FROM jsonb_array_elements(v_linha.opcoes) AS opt(value) LOOP
      v_opcao_nome := TRIM(COALESCE(v_opcao->>'nome', v_opcao->>'opcao_nome', ''));
      IF v_opcao_nome <> '' THEN
        SELECT COALESCE(preco_adicional, 0.00), categoria
        INTO v_preco_opcao_real, v_tipo_opcao
        FROM public.produto_opcoes
        WHERE produto_id = v_prod.id AND LOWER(TRIM(nome)) = LOWER(TRIM(v_opcao_nome)) AND ativo = true
        LIMIT 1;

        IF NOT FOUND THEN
          IF v_prod.opcoes IS NOT NULL AND position(LOWER(TRIM(v_opcao_nome)) IN LOWER(v_prod.opcoes)) > 0 THEN
            v_preco_opcao_real := 0.00;
          ELSE
            RETURN json_build_object(
              'success', false,
              'code', 'INVALID_PRODUCT_OPTION',
              'error', 'A opção "' || v_opcao_nome || '" não é válida para o item "' || v_prod.nome || '". Por favor, selecione as opções disponíveis no cardápio.',
              'produto_id', v_prod.id,
              'opcao', v_opcao_nome
            );
          END IF;
        END IF;

        v_adicionais_item := v_adicionais_item + v_preco_opcao_real;
        v_opcoes_canon := v_opcoes_canon || jsonb_build_object('nome', v_opcao_nome, 'preco_adicional', v_preco_opcao_real);
      END IF;
    END LOOP;

    -- Validação de briefing de personalização server-side (Frente 043)
    v_valida_pz := public.validar_personalizacao_produto(v_prod.id, v_linha.personalizacoes);
    IF (v_valida_pz->>'valido')::BOOLEAN IS NOT TRUE THEN
      RETURN json_build_object(
        'success', false,
        'code', v_valida_pz->>'erro',
        'error', v_valida_pz->>'mensagem',
        'campo_codigo', v_valida_pz->>'campo_codigo'
      );
    END IF;

    v_total := v_total + ((v_prod.preco + v_adicionais_item) * v_linha.quantidade);

    v_itens_json_canonical := v_itens_json_canonical || jsonb_build_object(
      'id', v_prod.id,
      'nome', v_prod.nome,
      'quantidade', v_linha.quantidade,
      'preco', v_prod.preco,
      'preco_unitario', v_prod.preco + v_adicionais_item,
      'subtotal', (v_prod.preco + v_adicionais_item) * v_linha.quantidade,
      'opcoes', v_opcoes_canon,
      'personalizacoes', v_linha.personalizacoes
    );
  END LOOP;

  -- 5. Taxa de entrega por distância (migration 052)
  -- A distância é cotada no servidor pela Cloudflare Function /api/frete
  -- (raio a partir da loja: até 4 km R$ 10, +R$ 5 a cada 4 km, até 20 km).
  -- Aqui o banco só aceita uma das faixas oficiais — qualquer outro valor
  -- (inclusive 0 em entrega) é recusado. Retirada é sempre grátis.
  IF LOWER(COALESCE(p_modalidade, 'entrega')) = 'retirada' THEN
    v_taxa := 0.00;
  ELSIF p_taxa_entrega IN (10.00, 15.00, 20.00, 25.00, 30.00) THEN
    v_taxa := p_taxa_entrega;
  ELSE
    RETURN json_build_object(
      'success', false,
      'code', 'TAXA_ENTREGA_INVALIDA',
      'error', 'Taxa de entrega inválida. Recalcule a entrega pelo endereço no checkout.'
    );
  END IF;

  v_total := v_total + v_taxa;

  -- 6. ETAPA 2: Gravação do Pedido primeiro com dados do Confectionery OS
  INSERT INTO public.pedidos (
    cliente_id,
    cliente_id_rel,
    nome_cliente,
    email_cliente,
    telefone_cliente,
    data_pedido,
    data_entrega,
    subtotal,
    desconto,
    total,
    taxa_entrega,
    valor_pago,
    saldo,
    modalidade_entrega,
    canal,
    pagamento,
    status_comercial,
    status_financeiro,
    status_operacional,
    status,
    status_pagamento,
    status_producao,
    expires_at,
    itens,
    itens_json,
    endereco_entrega
  ) VALUES (
    v_cliente_id,
    (SELECT c.id FROM public.clientes c WHERE c.auth_user_id = v_cliente_id LIMIT 1),
    v_nome_final,
    v_email_final,
    v_telefone_final,
    CURRENT_DATE,
    p_data_entrega,
    (v_total - v_taxa),
    0.00,
    v_total,
    v_taxa,
    0.00,
    v_total,
    COALESCE(p_modalidade, 'entrega'),
    'loja_online',
    p_pagamento,
    'aguardando_confirmacao',
    'nao_pago',
    'aguardando_producao',
    'Pendente',
    'aguardando_pagamento',
    'recebido',
    v_expires_at,
    array_to_string(v_nomes_itens, ' + '),
    v_itens_json_canonical,
    p_endereco_entrega
  ) RETURNING id, checkout_token INTO v_pedido_id, v_checkout_token;

  -- 7. ETAPA 3: pedido_itens POR LINHA com snapshots de produção (Etapa 2) e briefing (Etapa 43)
  FOR v_linha IN
    SELECT
      ord,
      (it->>'id')::BIGINT AS produto_id,
      GREATEST(1, COALESCE((it->>'quantidade')::INTEGER, 1)) AS quantidade,
      CASE WHEN jsonb_typeof(it->'opcoes') = 'array' THEN it->'opcoes' ELSE '[]'::jsonb END AS opcoes,
      CASE WHEN jsonb_typeof(it->'personalizacoes') = 'object' THEN it->'personalizacoes' ELSE '{}'::jsonb END AS personalizacoes
    FROM jsonb_array_elements(p_itens) WITH ORDINALITY AS t(it, ord)
    WHERE (it->>'id') IS NOT NULL AND (it->>'id') ~ '^\d+$'
    ORDER BY ord
  LOOP
    SELECT id, nome, preco, opcoes, pontos_producao, requer_aprovacao_personalizacao
    INTO v_prod
    FROM public.produtos WHERE id = v_linha.produto_id;

    v_pts_prod := COALESCE(v_prod.pontos_producao, 1.00);
    v_adicionais_item := 0.00;

    -- Define o status inicial do briefing (Frente 043)
    IF v_linha.personalizacoes IS NOT NULL AND v_linha.personalizacoes <> '{}'::jsonb THEN
      IF v_prod.requer_aprovacao_personalizacao THEN
        v_briefing_status := 'PENDENTE_REVISAO';
      ELSE
        v_briefing_status := 'APROVADO';
      END IF;
    ELSE
      v_briefing_status := 'DISPENSADO';
    END IF;

    INSERT INTO public.pedido_itens (
      pedido_id, produto_id, produto_nome_snapshot, quantidade, unidade,
      preco_base_snapshot, preco_adicionais, preco_unitario_snapshot, subtotal,
      pontos_producao_snapshot, briefing_status
    ) VALUES (
      v_pedido_id, v_prod.id, v_prod.nome, v_linha.quantidade, 'un',
      v_prod.preco, 0.00, v_prod.preco, (v_prod.preco * v_linha.quantidade),
      v_pts_prod, v_briefing_status
    ) RETURNING id INTO v_pedido_item_id;

    FOR v_opcao IN SELECT opt.value FROM jsonb_array_elements(v_linha.opcoes) AS opt(value) LOOP
      v_opcao_nome := TRIM(COALESCE(v_opcao->>'nome', v_opcao->>'opcao_nome', ''));
      IF v_opcao_nome <> '' THEN
        SELECT id, COALESCE(preco_adicional, 0.00) AS preco_adicional, categoria, COALESCE(pontos_producao_adicionais, 0.00) AS pontos_producao_adicionais
        INTO v_opt_rec
        FROM public.produto_opcoes
        WHERE produto_id = v_prod.id AND LOWER(TRIM(nome)) = LOWER(TRIM(v_opcao_nome)) AND ativo = true
        LIMIT 1;

        IF FOUND THEN
          INSERT INTO public.pedido_item_opcoes (pedido_item_id, produto_opcao_id, tipo, opcao_nome, preco_adicional, pontos_producao_adicionais_snapshot)
          VALUES (v_pedido_item_id, v_opt_rec.id, v_opt_rec.categoria, v_opcao_nome, v_opt_rec.preco_adicional, v_opt_rec.pontos_producao_adicionais);
          v_adicionais_item := v_adicionais_item + v_opt_rec.preco_adicional;
        ELSIF v_prod.opcoes IS NOT NULL AND position(LOWER(TRIM(v_opcao_nome)) IN LOWER(v_prod.opcoes)) > 0 THEN
          INSERT INTO public.pedido_item_opcoes (pedido_item_id, tipo, opcao_nome, preco_adicional, pontos_producao_adicionais_snapshot)
          VALUES (v_pedido_item_id, 'outro', v_opcao_nome, 0.00, 0.00);
        ELSE
          RAISE EXCEPTION 'Opção % não é válida para o produto %', v_opcao_nome, v_prod.nome;
        END IF;
      END IF;
    END LOOP;

    IF v_adicionais_item > 0 THEN
      UPDATE public.pedido_itens
      SET preco_adicionais = v_adicionais_item,
          preco_unitario_snapshot = preco_base_snapshot + v_adicionais_item,
          subtotal = (preco_base_snapshot + v_adicionais_item) * quantidade
      WHERE id = v_pedido_item_id;
    END IF;

    -- Gravação dos Snapshots de Personalização (PERS4 / PERS10)
    IF v_linha.personalizacoes IS NOT NULL AND v_linha.personalizacoes <> '{}'::jsonb THEN
      FOR v_campo IN
        SELECT *
        FROM public.produto_campos_personalizacao
        WHERE produto_id = v_prod.id AND ativo = true
        ORDER BY ordem ASC
      LOOP
        v_val_pz := v_linha.personalizacoes->(v_campo.codigo);
        IF v_val_pz IS NOT NULL AND jsonb_typeof(v_val_pz) <> 'null' THEN
          INSERT INTO public.pedido_item_personalizacoes (
            pedido_id,
            pedido_item_id,
            campo_id,
            codigo_snapshot,
            label_snapshot,
            tipo_snapshot,
            valor_jsonb,
            ordem_snapshot
          ) VALUES (
            v_pedido_id,
            v_pedido_item_id,
            v_campo.id,
            v_campo.codigo,
            v_campo.label,
            v_campo.tipo,
            v_val_pz,
            v_campo.ordem
          ) RETURNING id INTO v_pz_id;

          -- Se for tipo IMAGENS ou IMAGEM e contiver referências de storage
          IF v_campo.tipo IN ('IMAGEM', 'IMAGENS') AND jsonb_typeof(v_val_pz) = 'array' THEN
            FOR v_arq IN SELECT arq.value FROM jsonb_array_elements(v_val_pz) AS arq(value) LOOP
              IF (v_arq->>'storage_path') IS NOT NULL THEN
                INSERT INTO public.pedido_item_personalizacao_arquivos (
                  pedido_id,
                  pedido_item_id,
                  personalizacao_id,
                  storage_path,
                  mime_type,
                  tamanho_bytes,
                  sha256,
                  nome_original
                ) VALUES (
                  v_pedido_id,
                  v_pedido_item_id,
                  v_pz_id,
                  v_arq->>'storage_path',
                  COALESCE(v_arq->>'mime_type', 'image/jpeg'),
                  GREATEST(1, COALESCE((v_arq->>'tamanho_bytes')::BIGINT, 1024)),
                  v_arq->>'sha256',
                  COALESCE(v_arq->>'nome_original', 'referencia.jpg')
                );
              END IF;
            END LOOP;
          END IF;
        END IF;
      END LOOP;

      -- Observações livres do modal do produto (dedicatória, cor, alergias):
      -- snapshot próprio para aparecer no briefing/admin/KDS.
      IF NULLIF(trim(COALESCE(v_linha.personalizacoes->>'observacoes', '')), '') IS NOT NULL THEN
        INSERT INTO public.pedido_item_personalizacoes (
          pedido_id, pedido_item_id, campo_id, codigo_snapshot,
          label_snapshot, tipo_snapshot, valor_jsonb, ordem_snapshot
        ) VALUES (
          v_pedido_id, v_pedido_item_id, NULL, 'observacoes',
          'Observações', 'TEXTO_LONGO',
          to_jsonb(left(trim(v_linha.personalizacoes->>'observacoes'), 500)), 999
        );
      END IF;
    END IF;
  END LOOP;

  -- 7.1 RESERVA DE ESTOQUE pelo helper canônico (agrega por produto; flag reserva_estoque_ativa por item)
  v_reserva := public.reservar_estoque_itens_pedido(
    v_pedido_id,
    'Reserva temporária para novo pedido #' || v_pedido_id || ' (tolerância ' || GREATEST(1, COALESCE(v_cfg.hold_pix_loja_minutos, 30)) || ' min)',
    true
  );
  IF COALESCE((v_reserva->>'success')::BOOLEAN, false) = false THEN
    RAISE EXCEPTION 'Falha ao reservar estoque do pedido #%: %', v_pedido_id, COALESCE(v_reserva->>'error', 'estoque insuficiente');
  END IF;

  -- 8. Gravação do Histórico Inicial
  INSERT INTO public.pedido_status_historico (
    pedido_id, dimensao, status_anterior, status_novo, origem, metadata
  ) VALUES 
    (v_pedido_id, 'comercial', NULL, 'aguardando_confirmacao', 'cliente', jsonb_build_object('canal', 'loja_online')),
    (v_pedido_id, 'financeiro', NULL, 'nao_pago', 'cliente', jsonb_build_object('forma', p_pagamento)),
    (v_pedido_id, 'operacional', NULL, 'aguardando_producao', 'cliente', jsonb_build_object('modalidade', p_modalidade));

  RETURN json_build_object(
    'success', true,
    'pedido_id', v_pedido_id,
    'subtotal', (v_total - v_taxa),
    'total', v_total,
    'taxa_entrega', v_taxa,
    'checkout_token', v_checkout_token,
    'expires_at', v_expires_at
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth;

REVOKE ALL ON FUNCTION public.criar_pedido(JSONB, DATE, TEXT, TEXT, TEXT, TEXT, NUMERIC, TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.criar_pedido(JSONB, DATE, TEXT, TEXT, TEXT, TEXT, NUMERIC, TEXT, TEXT) TO anon, authenticated, service_role;

-- --------------------------------------------------------------------------
-- 3) ADMIN: QUALQUER ENDEREÇO + TAXA LIVRE (sem trava da vitrine)
-- --------------------------------------------------------------------------
-- Caminho autenticado do portal admin (criar_encomenda_admin/orçamentos),
-- separado do criar_pedido público acima, que continua restrito às faixas
-- oficiais e ao limite de 20 km estimados do checkout.
CREATE OR REPLACE FUNCTION public.validar_modalidade_frete(
  p_modalidade TEXT,
  p_taxa_informada NUMERIC DEFAULT 0.00,
  p_endereco TEXT DEFAULT NULL,
  p_desconto_frete NUMERIC DEFAULT 0.00,
  p_motivo_frete TEXT DEFAULT NULL
)
RETURNS JSONB AS $$
DECLARE
  v_cfg public.configuracoes_operacao := public.obter_config_operacao();
  v_mod TEXT := LOWER(TRIM(COALESCE(p_modalidade, 'retirada')));
  v_taxa_base NUMERIC(10,2) := 0.00;
  v_taxa_cobrada NUMERIC(10,2) := 0.00;
  v_desc_frete NUMERIC(10,2) := 0.00;
  v_end TEXT := NULLIF(TRIM(COALESCE(p_endereco, '')), '');
BEGIN
  IF v_mod = 'retirada' THEN
    RETURN jsonb_build_object(
      'success', true,
      'modalidade', 'retirada',
      'taxa_entrega_base', 0.00,
      'taxa_entrega_cobrada', 0.00,
      'desconto_frete', 0.00,
      'endereco_entrega', NULL
    );
  ELSIF v_mod = 'entrega' THEN
    -- Qualquer localidade é aceita no admin: sem trava de distância, CEP
    -- ou faixa. Só exige o endereço preenchido para a entrega acontecer.
    IF v_end IS NULL OR length(v_end) < 5 THEN
      RETURN jsonb_build_object('success', false, 'code', 'ADDRESS_REQUIRED_FOR_DELIVERY', 'error', 'Para entrega em domicílio, o endereço completo é obrigatório.');
    END IF;

    IF p_taxa_informada IS NOT NULL AND p_taxa_informada < 0.00 THEN
      RETURN jsonb_build_object('success', false, 'code', 'TAXA_ENTREGA_INVALIDA', 'error', 'Taxa de entrega inválida: informe R$ 0,00 ou mais.');
    END IF;

    -- Taxa informada é livre e respeitada como digitada (cotada pela
    -- /api/frete ou override manual, dentro ou fora das faixas da vitrine,
    -- inclusive R$ 0,00). Só NULL (não informada) usa o padrão da operação.
    v_taxa_base := CASE
      WHEN p_taxa_informada IS NULL THEN COALESCE(v_cfg.taxa_entrega_padrao, 15.00)
      ELSE ROUND(p_taxa_informada, 2)
    END;

    v_desc_frete := GREATEST(0.00, COALESCE(p_desconto_frete, 0.00));
    IF v_desc_frete > v_taxa_base THEN
      v_desc_frete := v_taxa_base;
    END IF;

    -- Governança de frete: desconto requer motivo; frete 100% grátis
    -- (taxa 0 ou desconto total) requer perfil Admin.
    IF v_desc_frete > 0.00 AND (p_motivo_frete IS NULL OR length(trim(p_motivo_frete)) < 5) THEN
      RETURN jsonb_build_object('success', false, 'code', 'SHIPPING_DISCOUNT_REASON_REQUIRED', 'error', 'Informe a justificativa do desconto de frete (mínimo 5 caracteres).');
    END IF;

    IF v_taxa_base - v_desc_frete <= 0.00 AND NOT public.is_admin()
       AND auth.role() IS DISTINCT FROM 'service_role' THEN
      RETURN jsonb_build_object('success', false, 'code', 'OPERATOR_FREE_SHIPPING_NOT_ALLOWED', 'error', 'Operadores não podem conceder frete 100% grátis. Informe a taxa ou peça a um Administrador.');
    END IF;

    v_taxa_cobrada := GREATEST(0.00, v_taxa_base - v_desc_frete);

    RETURN jsonb_build_object(
      'success', true,
      'modalidade', 'entrega',
      'taxa_entrega_base', v_taxa_base,
      'taxa_entrega_cobrada', v_taxa_cobrada,
      'desconto_frete', v_desc_frete,
      'endereco_entrega', v_end
    );
  ELSE
    RETURN jsonb_build_object('success', false, 'code', 'INVALID_MODALITY', 'error', 'Modalidade de entrega inválida. Use retirada ou entrega.');
  END IF;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth;

REVOKE ALL ON FUNCTION public.validar_modalidade_frete(TEXT, NUMERIC, TEXT, NUMERIC, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.validar_modalidade_frete(TEXT, NUMERIC, TEXT, NUMERIC, TEXT) TO authenticated, service_role;

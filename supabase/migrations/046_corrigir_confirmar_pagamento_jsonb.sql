-- ==============================================================================
-- 046 - CORRIGE confirmar_pagamento_pedido (041) EM PRODUÇÃO
-- ==============================================================================
-- A versão da 041 quebrava em runtime na baixa de estoque:
--   FOR v_item IN SELECT * FROM jsonb_array_elements(...)  -- v_item é RECORD
--   v_item->>'id'  =>  ERROR: operator does not exist: record ->> unknown
-- Recria a função idêntica à 041, só corrigindo o acesso ao elemento JSONB
-- (v_item.elem). A 041 também foi corrigida na fonte para instalações limpas.
-- ==============================================================================

CREATE OR REPLACE FUNCTION public.confirmar_pagamento_pedido(
  p_pedido_id bigint,
  p_status text DEFAULT 'approved'::text,
  p_mercado_pago_payment_id text DEFAULT NULL::text,
  p_valor numeric DEFAULT NULL::numeric,
  p_forma_pagamento text DEFAULT 'pix'::text,
  p_origem text DEFAULT 'webhook_mercadopago'::text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'auth'
AS $function$
DECLARE
  v_pedido RECORD;
  v_item RECORD;
  v_prod RECORD;
  v_prod_id BIGINT;
  v_qtd INTEGER;
  v_lancamento_id BIGINT;
BEGIN
  -- 7.1. Validação de idempotência por webhook_eventos
  IF p_mercado_pago_payment_id IS NOT NULL AND p_mercado_pago_payment_id <> '' AND p_mercado_pago_payment_id <> 'admin_manual' THEN
    IF EXISTS (
      SELECT 1 FROM public.gateway_webhook_eventos
      WHERE provider = 'mercadopago' 
        AND provider_payment_id = p_mercado_pago_payment_id 
        AND status = 'PROCESSADO'
    ) AND EXISTS (
      SELECT 1 FROM public.pedidos 
      WHERE id = p_pedido_id AND status_financeiro = 'pago'
    ) THEN
      RETURN json_build_object(
        'success', true,
        'message', 'Pagamento já processado anteriormente por webhook (idempotência garantida).',
        'pedido_id', p_pedido_id,
        'payment_id', p_mercado_pago_payment_id
      );
    END IF;
  END IF;

  -- 7.2. Busca o pedido com bloqueio pessimista por linha (SELECT FOR UPDATE)
  SELECT * INTO v_pedido
  FROM public.pedidos
  WHERE id = p_pedido_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN json_build_object('success', false, 'error', 'Pedido não encontrado no banco de dados.');
  END IF;

  -- Validação de integridade financeira do valor pago vs total do pedido
  IF p_valor IS NOT NULL AND ABS(p_valor - v_pedido.total) > 0.01 THEN
    RETURN json_build_object('success', false, 'error', 'Valor do pagamento (R$ ' || p_valor || ') diverge do total do pedido (R$ ' || v_pedido.total || ').');
  END IF;

  -- 7.3. Se já confirmado anteriormente, impede duplo processamento
  IF v_pedido.status_financeiro = 'pago' OR v_pedido.status_comercial = 'confirmado' THEN
    IF p_mercado_pago_payment_id IS NOT NULL AND p_mercado_pago_payment_id <> '' AND p_mercado_pago_payment_id <> 'admin_manual' THEN
      INSERT INTO public.pagamentos_processados (provider_id, pedido_id, forma, valor)
      VALUES (p_mercado_pago_payment_id, p_pedido_id, COALESCE(p_forma_pagamento, v_pedido.pagamento), COALESCE(p_valor, v_pedido.total))
      ON CONFLICT (provider_id) DO NOTHING;
    END IF;

    -- Tenta inicializar KDS caso ainda não estivesse inicializado
    BEGIN
      PERFORM public.kds_inicializar_pedido(p_pedido_id);
    EXCEPTION WHEN OTHERS THEN
      NULL;
    END;

    RETURN json_build_object(
      'success', true,
      'message', 'Pedido já estava confirmado anteriormente',
      'pedido_id', p_pedido_id,
      'status', v_pedido.status
    );
  END IF;

  -- Idempotência por Provider ID em pedido_pagamentos
  IF p_mercado_pago_payment_id IS NOT NULL AND p_mercado_pago_payment_id <> '' AND p_mercado_pago_payment_id <> 'admin_manual' THEN
    IF EXISTS (
      SELECT 1 FROM public.pedido_pagamentos
      WHERE provider = 'mercadopago' AND provider_payment_id = p_mercado_pago_payment_id
    ) THEN
      RETURN json_build_object(
        'success', true,
        'message', 'Pagamento já processado anteriormente em pedido_pagamentos (idempotência confirmada).',
        'pedido_id', p_pedido_id,
        'payment_id', p_mercado_pago_payment_id
      );
    END IF;
  END IF;

  -- 7.4. Registrar na tabela canônica pedido_pagamentos (dispara recálculo financeiro atômico)
  INSERT INTO public.pedido_pagamentos (
    pedido_id,
    valor,
    metodo,
    provider,
    provider_payment_id,
    status,
    pago_em,
    observacoes
  ) VALUES (
    p_pedido_id,
    COALESCE(p_valor, v_pedido.total),
    CASE 
      WHEN COALESCE(p_forma_pagamento, v_pedido.pagamento) ILIKE '%cartao%' THEN 'cartao'
      WHEN COALESCE(p_forma_pagamento, v_pedido.pagamento) ILIKE '%dinheiro%' THEN 'dinheiro'
      ELSE 'pix'
    END,
    CASE WHEN p_mercado_pago_payment_id = 'admin_manual' THEN 'manual' ELSE 'mercadopago' END,
    CASE WHEN p_mercado_pago_payment_id = 'admin_manual' THEN NULL ELSE p_mercado_pago_payment_id END,
    'aprovado',
    NOW(),
    'Confirmação de pagamento via ' || COALESCE(p_origem, 'gateway')
  )
  ON CONFLICT (provider, provider_payment_id) WHERE provider_payment_id IS NOT NULL DO NOTHING;

  -- 7.5. Atualiza dados comerciais e de gateway no pedido
  UPDATE public.pedidos
  SET 
    status_comercial = 'confirmado',
    status_operacional = CASE WHEN status_operacional = 'aguardando_producao' OR status_operacional IS NULL THEN 'aguardando_producao' ELSE status_operacional END,
    mercado_pago_status = COALESCE(p_status, 'approved'),
    mercado_pago_id = COALESCE(p_mercado_pago_payment_id, mercado_pago_id),
    updated_at = NOW()
  WHERE id = p_pedido_id;

  -- 7.6. Inicialização do KDS para a cozinha
  BEGIN
    PERFORM public.kds_inicializar_pedido(p_pedido_id);
  EXCEPTION WHEN OTHERS THEN
    NULL;
  END;

  -- 7.7. Baixa física e liberação da reserva no estoque (SELECT FOR UPDATE)
  IF v_pedido.itens_json IS NOT NULL AND jsonb_typeof(v_pedido.itens_json) = 'array' THEN
    FOR v_item IN SELECT value AS elem FROM jsonb_array_elements(v_pedido.itens_json)
    LOOP
      v_prod_id := (v_item.elem->>'id')::BIGINT;
      v_qtd := GREATEST(1, COALESCE((v_item.elem->>'quantidade')::INTEGER, 1));

      IF v_prod_id IS NOT NULL THEN
        SELECT id, nome, estoque_fisico, estoque_reservado, controlar_estoque
        INTO v_prod
        FROM public.produtos
        WHERE id = v_prod_id
        FOR UPDATE;

        IF FOUND AND (v_prod.controlar_estoque IS NOT FALSE) THEN
          -- Converte a reserva em baixa física real
          UPDATE public.produtos
          SET 
            estoque_reservado = GREATEST(0, estoque_reservado - v_qtd),
            estoque_fisico = GREATEST(0, estoque_fisico - v_qtd),
            updated_at = NOW()
          WHERE id = v_prod_id;

          INSERT INTO public.estoque_movimentacoes (
            produto_id,
            produto_nome,
            tipo,
            quantidade,
            saldo_resultante,
            motivo,
            pedido_id,
            usuario_nome
          ) VALUES (
            v_prod.id,
            v_prod.nome,
            'venda',
            v_qtd,
            GREATEST(0, v_prod.estoque_fisico - v_qtd),
            'Venda confirmada no Pedido #' || p_pedido_id,
            p_pedido_id,
            COALESCE(p_origem, 'Sistema / Mercado Pago')
          );
        END IF;
      END IF;
    END LOOP;
  END IF;

  -- 7.8. Baixa atômica de insumos da receita (Ficha Técnica)
  PERFORM public.dar_baixa_ingredientes_pedido(p_pedido_id);

  -- 7.9. Registra receita no financeiro com proteção de idempotência estrutural
  INSERT INTO public.financeiro_lancamentos (
    tipo,
    categoria,
    descricao,
    valor,
    data_lancamento,
    forma_pagamento,
    pedido_id,
    origem_tipo,
    origem_id,
    evento,
    observacoes
  ) VALUES (
    'receita',
    'Vendas',
    'Venda do Pedido #' || p_pedido_id || ' (' || v_pedido.nome_cliente || ')',
    COALESCE(p_valor, v_pedido.total),
    CURRENT_DATE,
    COALESCE(p_forma_pagamento, v_pedido.pagamento, 'pix'),
    p_pedido_id,
    'pedido_pagamento',
    p_pedido_id,
    'recebimento',
    'Confirmação via ' || COALESCE(p_origem, 'Mercado Pago') ||
      CASE 
        WHEN p_mercado_pago_payment_id IS NOT NULL AND p_mercado_pago_payment_id <> '' 
        THEN ' [ID: ' || p_mercado_pago_payment_id || ']' 
        ELSE '' 
      END
  )
  ON CONFLICT (origem_tipo, origem_id, evento) WHERE origem_id IS NOT NULL AND evento IS NOT NULL DO NOTHING;

  -- 7.10. Grava registro na tabela de pagamentos processados (idempotência)
  IF p_mercado_pago_payment_id IS NOT NULL AND p_mercado_pago_payment_id <> '' AND p_mercado_pago_payment_id <> 'admin_manual' THEN
    INSERT INTO public.pagamentos_processados (
      provider_id,
      pedido_id,
      forma,
      valor
    ) VALUES (
      p_mercado_pago_payment_id,
      p_pedido_id,
      COALESCE(p_forma_pagamento, v_pedido.pagamento),
      COALESCE(p_valor, v_pedido.total)
    )
    ON CONFLICT (provider_id) DO NOTHING;
  END IF;

  -- 7.11. Registro no Histórico de Status
  INSERT INTO public.pedido_status_historico (
    pedido_id,
    dimensao,
    status_anterior,
    status_novo,
    origem,
    metadata
  ) VALUES (
    p_pedido_id,
    'financeiro',
    v_pedido.status_financeiro,
    'pago',
    CASE WHEN p_origem ILIKE '%admin%' THEN 'admin' WHEN p_origem ILIKE '%webhook%' THEN 'webhook_mercadopago' ELSE 'sistema' END,
    jsonb_build_object('provider_payment_id', p_mercado_pago_payment_id, 'valor', COALESCE(p_valor, v_pedido.total), 'origem', p_origem)
  );

  INSERT INTO public.pedido_status_historico (
    pedido_id,
    dimensao,
    status_anterior,
    status_novo,
    origem,
    metadata
  ) VALUES (
    p_pedido_id,
    'comercial',
    v_pedido.status_comercial,
    'confirmado',
    CASE WHEN p_origem ILIKE '%admin%' THEN 'admin' WHEN p_origem ILIKE '%webhook%' THEN 'webhook_mercadopago' ELSE 'sistema' END,
    jsonb_build_object('motivo', 'pagamento_confirmado')
  );

  RETURN json_build_object(
    'success', true,
    'pedido_id', p_pedido_id,
    'status', 'Confirmado',
    'status_comercial', 'confirmado',
    'status_financeiro', 'pago',
    'status_operacional', 'aguardando_producao'
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.confirmar_pagamento_pedido(bigint, text, text, numeric, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.confirmar_pagamento_pedido(bigint, text, text, numeric, text, text) TO authenticated, service_role;


-- ==============================================================================
-- LUNOCA DOCERIA - MIGRATION 053: E-MAIL TRANSACIONAL (OUTBOX + BREVO)
-- ==============================================================================
-- Espelha o desenho do WhatsApp (migrations 039/040):
-- 1. comunicacao_email_outbox = fila técnica com claim/lease e idempotência.
-- 2. Zero chamadas HTTP em triggers: o envio é do dispatcher
--    (functions/api/email/dispatcher.js, chamado pelo cron a cada 5 min).
-- 3. Não-bloqueio: e-mail ausente/inválido/placeholder não enfileira e
--    nenhuma falha de enfileiramento bloqueia o pedido (WARNING apenas).
-- 4. Remetente: pedidos@lunocadoceria.com.br ("Lunoca Doceria Gourmet"),
--    enviado via API do Brevo com a chave BREVO_API_KEY (secret Cloudflare).
-- ==============================================================================

-- ------------------------------------------------------------------------------
-- 1. TABELA: COMUNICACAO_EMAIL_OUTBOX
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.comunicacao_email_outbox (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  pedido_id BIGINT REFERENCES public.pedidos(id) ON DELETE RESTRICT,
  orcamento_id BIGINT REFERENCES public.orcamentos(id) ON DELETE RESTRICT,
  tipo VARCHAR(50) NOT NULL,
  destinatario TEXT NOT NULL,
  nome_destinatario TEXT,
  assunto TEXT NOT NULL,
  corpo_html TEXT NOT NULL,
  corpo_texto TEXT NOT NULL,
  chave_idempotencia VARCHAR(150) NOT NULL UNIQUE,
  status VARCHAR(20) NOT NULL DEFAULT 'PENDENTE'
    CHECK (status IN ('PENDENTE', 'PROCESSANDO', 'ENVIADO', 'FALHA', 'CANCELADO')),
  disparar_em TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  proxima_tentativa TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  tentativas INTEGER NOT NULL DEFAULT 0,
  max_tentativas INTEGER NOT NULL DEFAULT 5,
  claim_token UUID,
  claimed_em TIMESTAMPTZ,
  lease_expira_em TIMESTAMPTZ,
  cancelamento_solicitado BOOLEAN NOT NULL DEFAULT false,
  provider VARCHAR(50),
  provider_id VARCHAR(150),
  ultimo_erro TEXT,
  criado_em TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  enviado_em TIMESTAMPTZ,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_email_outbox_fila
  ON public.comunicacao_email_outbox (status, disparar_em, proxima_tentativa)
  WHERE status IN ('PENDENTE', 'PROCESSANDO');

CREATE INDEX IF NOT EXISTS idx_email_outbox_lease
  ON public.comunicacao_email_outbox (status, lease_expira_em)
  WHERE status = 'PROCESSANDO';

CREATE INDEX IF NOT EXISTS idx_email_outbox_pedido
  ON public.comunicacao_email_outbox (pedido_id);

CREATE INDEX IF NOT EXISTS idx_email_outbox_orcamento
  ON public.comunicacao_email_outbox (orcamento_id);

-- ------------------------------------------------------------------------------
-- 2. HELPERS: ESCAPE HTML E VALIDAÇÃO DE E-MAIL
-- ------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.email_escape_html(p_texto TEXT)
RETURNS TEXT AS $$
BEGIN
  RETURN replace(replace(replace(replace(replace(
    COALESCE(p_texto, ''),
    '&', '&amp;'), '<', '&lt;'), '>', '&gt;'), '"', '&quot;'), '''', '&#39;');
END;
$$ LANGUAGE plpgsql IMMUTABLE;

-- Válido = formato básico e fora do domínio da loja (placeholders internos
-- cliente@/visitante@/balcao@lunocadoceria.com.br nunca recebem disparo).
CREATE OR REPLACE FUNCTION public.email_destinatario_valido(p_email TEXT)
RETURNS BOOLEAN AS $$
DECLARE
  v_email TEXT := lower(btrim(COALESCE(p_email, '')));
BEGIN
  RETURN v_email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'
     AND v_email NOT LIKE '%@lunocadoceria.com.br';
END;
$$ LANGUAGE plpgsql IMMUTABLE;

-- ------------------------------------------------------------------------------
-- 3. RPC: EMAIL_ENFILEIRAR_TRANSACIONAL (INTERNA, FAIL-SAFE)
-- ------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.email_enfileirar_transacional(
  p_tipo TEXT,
  p_pedido_id BIGINT DEFAULT NULL,
  p_orcamento_id BIGINT DEFAULT NULL,
  p_disparar_em TIMESTAMPTZ DEFAULT NOW()
)
RETURNS JSONB AS $$
DECLARE
  v_chave_idemp VARCHAR(150);
  v_existente RECORD;
  v_email TEXT;
  v_nome TEXT;
  v_total NUMERIC(10,2);
  v_valor_pago NUMERIC(10,2);
  v_data_ent TEXT;
  v_hora_ent TEXT;
  v_end_ent TEXT;
  v_modalidade TEXT;
  v_numero TEXT;
  v_assunto TEXT;
  v_titulo TEXT;
  v_mensagem TEXT;
  v_detalhes TEXT := '';
  v_detalhes_html TEXT := '';
  v_corpo_texto TEXT;
  v_corpo_html TEXT;
  v_outbox_id UUID;
BEGIN
  IF p_pedido_id IS NOT NULL THEN
    v_chave_idemp := p_tipo || ':pedido:' || p_pedido_id;
  ELSIF p_orcamento_id IS NOT NULL THEN
    v_chave_idemp := p_tipo || ':orcamento:' || p_orcamento_id;
  ELSE
    RETURN jsonb_build_object('success', false, 'error', 'ENTIDADE_NAO_FORNECIDA');
  END IF;

  SELECT id, status INTO v_existente
  FROM public.comunicacao_email_outbox
  WHERE chave_idempotencia = v_chave_idemp;

  IF FOUND THEN
    RETURN jsonb_build_object('success', true, 'idempotente', true,
      'outbox_id', v_existente.id, 'status', v_existente.status);
  END IF;

  IF p_pedido_id IS NOT NULL THEN
    SELECT email_cliente, nome_cliente, total, valor_pago,
           to_char(data_entrega, 'DD/MM/YYYY'),
           to_char(hora_entrega, 'HH24:MI'),
           endereco_entrega, modalidade_entrega
    INTO v_email, v_nome, v_total, v_valor_pago,
         v_data_ent, v_hora_ent, v_end_ent, v_modalidade
    FROM public.pedidos WHERE id = p_pedido_id;
    IF NOT FOUND THEN
      RETURN jsonb_build_object('success', false, 'error', 'PEDIDO_NAO_ENCONTRADO');
    END IF;
    v_numero := '#' || p_pedido_id;
  ELSE
    SELECT cliente_email, cliente_nome, total,
           to_char(data_evento, 'DD/MM/YYYY'), to_char(hora_evento, 'HH24:MI'),
           endereco_entrega, tipo_entrega, numero
    INTO v_email, v_nome, v_total, v_data_ent, v_hora_ent,
         v_end_ent, v_modalidade, v_numero
    FROM public.orcamentos WHERE id = p_orcamento_id;
    IF NOT FOUND THEN
      RETURN jsonb_build_object('success', false, 'error', 'ORCAMENTO_NAO_ENCONTRADO');
    END IF;
    v_numero := '#' || COALESCE(v_numero, p_orcamento_id::TEXT);
  END IF;

  -- Sem e-mail válido/placeholder: não enfileira (sem erro, sem bloqueio).
  IF NOT public.email_destinatario_valido(v_email) THEN
    RETURN jsonb_build_object('success', true, 'suprimido', true,
      'motivo', 'EMAIL_INVALIDO_OU_PLACEHOLDER');
  END IF;

  v_nome := COALESCE(NULLIF(btrim(v_nome), ''), 'Cliente');

  CASE p_tipo
    WHEN 'PEDIDO_CRIADO' THEN
      v_titulo := 'Pedido recebido!';
      v_assunto := 'Pedido ' || v_numero || ' recebido — Lunoca Doceria Gourmet';
      v_mensagem := 'Recebemos o seu pedido ' || v_numero || ' e já estamos cuidando de tudo com carinho.';
    WHEN 'PAGAMENTO_CONFIRMADO' THEN
      v_titulo := 'Pagamento confirmado!';
      v_assunto := 'Pagamento confirmado do pedido ' || v_numero || ' — Lunoca Doceria Gourmet';
      v_mensagem := 'O pagamento do pedido ' || v_numero || ' foi aprovado. Muito obrigado!';
    WHEN 'PEDIDO_PRONTO' THEN
      v_titulo := 'Seu pedido está pronto!';
      v_assunto := 'Pedido ' || v_numero || ' pronto — Lunoca Doceria Gourmet';
      v_mensagem := 'O pedido ' || v_numero || ' está pronto' ||
        CASE WHEN v_modalidade = 'retirada' THEN ' para retirada na loja.' ELSE '.' END;
    WHEN 'SAIU_PARA_ENTREGA' THEN
      v_titulo := 'Saiu para entrega!';
      v_assunto := 'Pedido ' || v_numero || ' saiu para entrega — Lunoca Doceria Gourmet';
      v_mensagem := 'O pedido ' || v_numero || ' saiu para entrega e está a caminho.';
    WHEN 'PEDIDO_ENTREGUE' THEN
      v_titulo := 'Pedido entregue!';
      v_assunto := 'Pedido ' || v_numero || ' entregue — Lunoca Doceria Gourmet';
      v_mensagem := 'O pedido ' || v_numero || ' foi entregue. Esperamos que você ame cada pedacinho!';
    WHEN 'PEDIDO_RETIRADO' THEN
      v_titulo := 'Retirada concluída!';
      v_assunto := 'Pedido ' || v_numero || ' retirado — Lunoca Doceria Gourmet';
      v_mensagem := 'A retirada do pedido ' || v_numero || ' foi concluída. Bom apetite!';
    WHEN 'ORCAMENTO_APROVADO' THEN
      v_titulo := 'Orçamento aprovado!';
      v_assunto := 'Orçamento ' || v_numero || ' aprovado — Lunoca Doceria Gourmet';
      v_mensagem := 'O orçamento ' || v_numero || ' foi aprovado. Já estamos preparando tudo para o seu evento.';
    ELSE
      RETURN jsonb_build_object('success', false, 'error', 'TIPO_DESCONHECIDO');
  END CASE;

  IF v_total IS NOT NULL THEN
    v_detalhes := v_detalhes || 'Total: R$ ' || to_char(v_total, 'FM999G990D00') || E'\n';
    v_detalhes_html := v_detalhes_html || '<p style="margin:4px 0"><strong>Total:</strong> R$ ' ||
      to_char(v_total, 'FM999G990D00') || '</p>';
  END IF;
  IF p_tipo = 'PAGAMENTO_CONFIRMADO' AND v_valor_pago IS NOT NULL AND v_valor_pago > 0 THEN
    v_detalhes := v_detalhes || 'Valor pago: R$ ' || to_char(v_valor_pago, 'FM999G990D00') || E'\n';
    v_detalhes_html := v_detalhes_html || '<p style="margin:4px 0"><strong>Valor pago:</strong> R$ ' ||
      to_char(v_valor_pago, 'FM999G990D00') || '</p>';
  END IF;
  IF v_data_ent IS NOT NULL AND p_tipo IN ('PEDIDO_CRIADO', 'PAGAMENTO_CONFIRMADO', 'ORCAMENTO_APROVADO') THEN
    v_detalhes := v_detalhes || 'Data: ' || v_data_ent ||
      CASE WHEN v_hora_ent IS NOT NULL THEN ' às ' || v_hora_ent ELSE '' END || E'\n';
    v_detalhes_html := v_detalhes_html || '<p style="margin:4px 0"><strong>Data:</strong> ' ||
      v_data_ent || CASE WHEN v_hora_ent IS NOT NULL THEN ' às ' || v_hora_ent ELSE '' END || '</p>';
  END IF;
  IF p_tipo = 'SAIU_PARA_ENTREGA' AND v_end_ent IS NOT NULL AND btrim(v_end_ent) <> '' THEN
    v_detalhes := v_detalhes || 'Endereço: ' || v_end_ent || E'\n';
    v_detalhes_html := v_detalhes_html || '<p style="margin:4px 0"><strong>Endereço:</strong> ' ||
      public.email_escape_html(v_end_ent) || '</p>';
  END IF;

  v_corpo_texto :=
    'Olá, ' || v_nome || '!' || E'\n\n' || v_mensagem || E'\n\n' || v_detalhes ||
    E'\nQualquer dúvida, fale com a gente no WhatsApp (83) 99636-4748.' ||
    E'\nLunoca Doceria Gourmet — https://www.lunocadoceria.com.br' ||
    E'\nSegunda a sábado, 9h às 16h (exceto feriados).';

  v_corpo_html :=
    '<div style="font-family:Montserrat,Arial,sans-serif;max-width:560px;margin:0 auto;' ||
    'border:1px solid #E7DCF7;border-radius:16px;overflow:hidden">' ||
    '<div style="background:#8E5CD9;color:#ffffff;padding:20px 24px">' ||
    '<div style="font-size:22px;font-weight:700">Lunoca Doceria Gourmet</div>' ||
    '<div style="font-size:13px;opacity:.9">Doces feitos com amor</div></div>' ||
    '<div style="padding:24px;color:#3B2A4A">' ||
    '<h1 style="font-size:20px;margin:0 0 12px;color:#8E5CD9">' || v_titulo || '</h1>' ||
    '<p style="margin:0 0 12px">Olá, ' || public.email_escape_html(v_nome) || '!</p>' ||
    '<p style="margin:0 0 16px">' || public.email_escape_html(v_mensagem) || '</p>' ||
    v_detalhes_html ||
    '<p style="margin:20px 0 0">Qualquer dúvida, fale com a gente no WhatsApp ' ||
    '<a href="https://wa.me/5583996364748" style="color:#8E5CD9">(83) 99636-4748</a>.</p>' ||
    '</div>' ||
    '<div style="background:#F6F0FD;color:#6E5A8A;padding:16px 24px;font-size:12px">' ||
    '<a href="https://www.lunocadoceria.com.br" style="color:#8E5CD9">www.lunocadoceria.com.br</a>' ||
    ' · Segunda a sábado, 9h às 16h (exceto feriados)</div></div>';

  INSERT INTO public.comunicacao_email_outbox (
    pedido_id, orcamento_id, tipo, destinatario, nome_destinatario,
    assunto, corpo_html, corpo_texto, chave_idempotencia,
    disparar_em, proxima_tentativa
  ) VALUES (
    p_pedido_id, p_orcamento_id, p_tipo, lower(btrim(v_email)), v_nome,
    v_assunto, v_corpo_html, v_corpo_texto, v_chave_idemp,
    COALESCE(p_disparar_em, NOW()), COALESCE(p_disparar_em, NOW())
  )
  ON CONFLICT (chave_idempotencia) DO NOTHING
  RETURNING id INTO v_outbox_id;

  RETURN jsonb_build_object('success', true, 'idempotente', v_outbox_id IS NULL,
    'outbox_id', v_outbox_id, 'status', 'PENDENTE');
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, extensions;

-- ------------------------------------------------------------------------------
-- 4. RPC: EMAIL_OBTER_PROXIMOS_ENVIOS (CLAIM & LEASE COM SKIP LOCKED)
-- ------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.email_obter_proximos_envios(
  p_limite INT DEFAULT 10,
  p_lease_segundos INT DEFAULT 60
)
RETURNS TABLE (
  outbox_id UUID,
  claim_token UUID,
  pedido_id BIGINT,
  orcamento_id BIGINT,
  tipo VARCHAR(50),
  destinatario TEXT,
  nome_destinatario TEXT,
  assunto TEXT,
  corpo_html TEXT,
  corpo_texto TEXT,
  chave_idempotencia VARCHAR(150),
  tentativas INT,
  lease_expira_em TIMESTAMPTZ
) AS $$
DECLARE
  v_new_token UUID := gen_random_uuid();
  v_lease_exp TIMESTAMPTZ := NOW() + (GREATEST(COALESCE(p_lease_segundos, 60), 10) || ' seconds')::INTERVAL;
BEGIN
  IF auth.role() = 'authenticated' OR auth.role() = 'anon' THEN
    RAISE EXCEPTION 'PERMISSION_DENIED: Acesso restrito a service_role' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  WITH selecionados AS (
    SELECT o.id
    FROM public.comunicacao_email_outbox o
    WHERE (
      (o.status = 'PENDENTE' AND o.disparar_em <= NOW() AND o.proxima_tentativa <= NOW())
      OR
      (o.status = 'PROCESSANDO' AND o.lease_expira_em < NOW())
    )
    ORDER BY o.proxima_tentativa ASC
    LIMIT GREATEST(COALESCE(p_limite, 10), 1)
    FOR UPDATE SKIP LOCKED
  ),
  atualizados AS (
    UPDATE public.comunicacao_email_outbox o
    SET status = 'PROCESSANDO',
        claim_token = v_new_token,
        claimed_em = NOW(),
        lease_expira_em = v_lease_exp,
        updated_at = NOW()
    FROM selecionados s
    WHERE o.id = s.id
    RETURNING o.id, o.claim_token, o.pedido_id, o.orcamento_id, o.tipo,
              o.destinatario, o.nome_destinatario, o.assunto, o.corpo_html,
              o.corpo_texto, o.chave_idempotencia, o.tentativas, o.lease_expira_em
  )
  SELECT a.id, a.claim_token, a.pedido_id, a.orcamento_id, a.tipo,
         a.destinatario, a.nome_destinatario, a.assunto, a.corpo_html,
         a.corpo_texto, a.chave_idempotencia, a.tentativas, a.lease_expira_em
  FROM atualizados a;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, extensions;

-- ------------------------------------------------------------------------------
-- 5. RPC: EMAIL_CONFIRMAR_ENVIO
-- ------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.email_confirmar_envio(
  p_outbox_id UUID,
  p_claim_token UUID,
  p_provider VARCHAR(50),
  p_provider_id VARCHAR(150)
)
RETURNS JSONB AS $$
DECLARE
  v_row RECORD;
BEGIN
  IF auth.role() = 'authenticated' OR auth.role() = 'anon' THEN
    RAISE EXCEPTION 'PERMISSION_DENIED: Acesso restrito a service_role' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_row FROM public.comunicacao_email_outbox
  WHERE id = p_outbox_id FOR UPDATE;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'code', 'NOT_FOUND',
      'error', 'Registro outbox não encontrado.');
  END IF;

  IF v_row.status <> 'PROCESSANDO' OR v_row.claim_token IS NULL
     OR v_row.claim_token <> p_claim_token THEN
    RAISE EXCEPTION 'EMAIL_CLAIM_INVALID: Token de claim expirado ou inválido' USING ERRCODE = 'P0001';
  END IF;

  IF v_row.cancelamento_solicitado IS TRUE THEN
    UPDATE public.comunicacao_email_outbox
    SET status = 'CANCELADO', claim_token = NULL, lease_expira_em = NULL,
        updated_at = NOW()
    WHERE id = p_outbox_id;
    RETURN jsonb_build_object('success', true, 'cancelado', true, 'status', 'CANCELADO');
  END IF;

  UPDATE public.comunicacao_email_outbox
  SET status = 'ENVIADO', provider = p_provider, provider_id = p_provider_id,
      enviado_em = NOW(), claim_token = NULL, lease_expira_em = NULL,
      updated_at = NOW()
  WHERE id = p_outbox_id;

  RETURN jsonb_build_object('success', true, 'status', 'ENVIADO',
    'provider_id', p_provider_id);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, extensions;

-- ------------------------------------------------------------------------------
-- 6. RPC: EMAIL_REGISTRAR_FALHA (BACKOFF PERSISTIDO)
-- ------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.email_registrar_falha(
  p_outbox_id UUID,
  p_claim_token UUID,
  p_erro TEXT
)
RETURNS JSONB AS $$
DECLARE
  v_row RECORD;
  v_novas_tentativas INT;
  v_novo_status VARCHAR(20);
  v_prox_tentativa TIMESTAMPTZ;
BEGIN
  IF auth.role() = 'authenticated' OR auth.role() = 'anon' THEN
    RAISE EXCEPTION 'PERMISSION_DENIED: Acesso restrito a service_role' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_row FROM public.comunicacao_email_outbox
  WHERE id = p_outbox_id FOR UPDATE;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'code', 'NOT_FOUND',
      'error', 'Registro outbox não encontrado.');
  END IF;

  IF v_row.status <> 'PROCESSANDO' OR v_row.claim_token IS NULL
     OR v_row.claim_token <> p_claim_token THEN
    RAISE EXCEPTION 'EMAIL_CLAIM_INVALID: Token de claim expirado ou inválido' USING ERRCODE = 'P0001';
  END IF;

  v_novas_tentativas := v_row.tentativas + 1;

  IF v_novas_tentativas >= v_row.max_tentativas THEN
    v_novo_status := 'FALHA';
    v_prox_tentativa := v_row.proxima_tentativa;
  ELSE
    v_novo_status := 'PENDENTE';
    CASE v_novas_tentativas
      WHEN 1 THEN v_prox_tentativa := NOW() + INTERVAL '1 minute';
      WHEN 2 THEN v_prox_tentativa := NOW() + INTERVAL '5 minutes';
      WHEN 3 THEN v_prox_tentativa := NOW() + INTERVAL '15 minutes';
      ELSE        v_prox_tentativa := NOW() + INTERVAL '60 minutes';
    END CASE;
  END IF;

  UPDATE public.comunicacao_email_outbox
  SET status = v_novo_status, tentativas = v_novas_tentativas,
      proxima_tentativa = v_prox_tentativa, ultimo_erro = p_erro,
      claim_token = NULL, lease_expira_em = NULL, updated_at = NOW()
  WHERE id = p_outbox_id;

  RETURN jsonb_build_object('success', true, 'status', v_novo_status,
    'tentativas', v_novas_tentativas, 'proxima_tentativa', v_prox_tentativa);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, extensions;

-- ------------------------------------------------------------------------------
-- 7. TRIGGERS: PEDIDOS E ORÇAMENTOS (MESMOS EVENTOS DO WHATSAPP + CRIADO)
-- ------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.trg_email_pedidos_fn()
RETURNS TRIGGER AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    BEGIN
      PERFORM public.email_enfileirar_transacional(
        p_tipo := 'PEDIDO_CRIADO', p_pedido_id := NEW.id);
      -- Pedido já nasce pago (ex.: balcão/PDV): confirma pagamento também.
      IF NEW.status_financeiro = 'pago' THEN
        PERFORM public.email_enfileirar_transacional(
          p_tipo := 'PAGAMENTO_CONFIRMADO', p_pedido_id := NEW.id);
      END IF;
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'Falha não bloqueante ao enfileirar e-mail para pedido %: %', NEW.id, SQLERRM;
    END;
    RETURN NEW;
  END IF;

  -- Cancelamento: cancela pendentes, sinaliza os em processamento.
  IF (NEW.status_operacional = 'cancelado' AND OLD.status_operacional <> 'cancelado')
     OR (NEW.status = 'Cancelado' AND (OLD.status IS NULL OR OLD.status <> 'Cancelado'))
     OR (NEW.status_comercial = 'cancelado' AND OLD.status_comercial <> 'cancelado') THEN
    UPDATE public.comunicacao_email_outbox
    SET status = 'CANCELADO', updated_at = NOW()
    WHERE pedido_id = NEW.id AND status = 'PENDENTE';

    UPDATE public.comunicacao_email_outbox
    SET cancelamento_solicitado = true, updated_at = NOW()
    WHERE pedido_id = NEW.id AND status = 'PROCESSANDO';

    RETURN NEW;
  END IF;

  BEGIN
    IF NEW.status_operacional = 'pronto' AND OLD.status_operacional <> 'pronto' THEN
      PERFORM public.email_enfileirar_transacional(
        p_tipo := 'PEDIDO_PRONTO', p_pedido_id := NEW.id);
    END IF;
    IF NEW.status_operacional = 'saiu_para_entrega' AND OLD.status_operacional <> 'saiu_para_entrega' THEN
      PERFORM public.email_enfileirar_transacional(
        p_tipo := 'SAIU_PARA_ENTREGA', p_pedido_id := NEW.id);
    END IF;
    IF NEW.status_operacional = 'entregue' AND OLD.status_operacional <> 'entregue' THEN
      PERFORM public.email_enfileirar_transacional(
        p_tipo := 'PEDIDO_ENTREGUE', p_pedido_id := NEW.id);
    END IF;
    IF NEW.status_operacional = 'retirado' AND OLD.status_operacional <> 'retirado' THEN
      PERFORM public.email_enfileirar_transacional(
        p_tipo := 'PEDIDO_RETIRADO', p_pedido_id := NEW.id);
    END IF;
    IF NEW.status_financeiro = 'pago' AND OLD.status_financeiro <> 'pago' THEN
      PERFORM public.email_enfileirar_transacional(
        p_tipo := 'PAGAMENTO_CONFIRMADO', p_pedido_id := NEW.id);
    END IF;
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'Falha não bloqueante ao enfileirar e-mail para pedido %: %', NEW.id, SQLERRM;
  END;

  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, extensions;

DROP TRIGGER IF EXISTS trg_email_pedidos ON public.pedidos;
CREATE TRIGGER trg_email_pedidos
AFTER INSERT OR UPDATE OF status_operacional, status_financeiro, status, status_comercial
ON public.pedidos
FOR EACH ROW
EXECUTE FUNCTION public.trg_email_pedidos_fn();

CREATE OR REPLACE FUNCTION public.trg_email_orcamentos_fn()
RETURNS TRIGGER AS $$
BEGIN
  BEGIN
    IF NEW.status = 'aprovado' AND OLD.status <> 'aprovado' THEN
      PERFORM public.email_enfileirar_transacional(
        p_tipo := 'ORCAMENTO_APROVADO', p_orcamento_id := NEW.id);
    END IF;
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'Falha não bloqueante ao enfileirar e-mail para orçamento %: %', NEW.id, SQLERRM;
  END;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, extensions;

DROP TRIGGER IF EXISTS trg_email_orcamentos ON public.orcamentos;
CREATE TRIGGER trg_email_orcamentos
AFTER UPDATE OF status
ON public.orcamentos
FOR EACH ROW
EXECUTE FUNCTION public.trg_email_orcamentos_fn();

-- ------------------------------------------------------------------------------
-- 8. RPC ADMINISTRATIVA (LEITURA, ESPELHA WHATSAPP_LISTAR_ENVIOS_ADMIN)
-- ------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.email_listar_envios_admin(
  p_pedido_id BIGINT DEFAULT NULL,
  p_orcamento_id BIGINT DEFAULT NULL,
  p_status TEXT DEFAULT NULL,
  p_limite INT DEFAULT 50
)
RETURNS TABLE (
  id UUID,
  pedido_id BIGINT,
  orcamento_id BIGINT,
  tipo VARCHAR(50),
  destinatario TEXT,
  assunto TEXT,
  status VARCHAR(20),
  tentativas INT,
  criado_em TIMESTAMPTZ,
  enviado_em TIMESTAMPTZ,
  ultimo_erro TEXT
) AS $$
BEGIN
  IF NOT public.is_admin_or_operator() THEN
    RAISE EXCEPTION 'PERMISSION_DENIED: Acesso restrito a administradores e operadores' USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  SELECT o.id, o.pedido_id, o.orcamento_id, o.tipo, o.destinatario,
         o.assunto, o.status, o.tentativas, o.criado_em, o.enviado_em,
         o.ultimo_erro
  FROM public.comunicacao_email_outbox o
  WHERE (p_pedido_id IS NULL OR o.pedido_id = p_pedido_id)
    AND (p_orcamento_id IS NULL OR o.orcamento_id = p_orcamento_id)
    AND (p_status IS NULL OR o.status = p_status)
  ORDER BY o.criado_em DESC
  LIMIT GREATEST(COALESCE(p_limite, 50), 1);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, extensions;

-- ------------------------------------------------------------------------------
-- 9. RLS FAIL-CLOSED E REVOGAÇÃO DE PRIVILÉGIOS
-- ------------------------------------------------------------------------------
ALTER TABLE public.comunicacao_email_outbox ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS p_email_outbox_select ON public.comunicacao_email_outbox;
CREATE POLICY p_email_outbox_select ON public.comunicacao_email_outbox
  FOR SELECT TO authenticated
  USING (public.is_admin_or_operator());

REVOKE ALL ON FUNCTION public.email_enfileirar_transacional(TEXT, BIGINT, BIGINT, TIMESTAMPTZ) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.email_enfileirar_transacional(TEXT, BIGINT, BIGINT, TIMESTAMPTZ) TO service_role;

REVOKE ALL ON FUNCTION public.email_obter_proximos_envios(INT, INT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.email_obter_proximos_envios(INT, INT) TO service_role;

REVOKE ALL ON FUNCTION public.email_confirmar_envio(UUID, UUID, VARCHAR, VARCHAR) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.email_confirmar_envio(UUID, UUID, VARCHAR, VARCHAR) TO service_role;

REVOKE ALL ON FUNCTION public.email_registrar_falha(UUID, UUID, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.email_registrar_falha(UUID, UUID, TEXT) TO service_role;

REVOKE ALL ON FUNCTION public.email_listar_envios_admin(BIGINT, BIGINT, TEXT, INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.email_listar_envios_admin(BIGINT, BIGINT, TEXT, INT) TO authenticated, service_role;

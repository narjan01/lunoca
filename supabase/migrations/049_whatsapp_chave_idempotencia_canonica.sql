-- ==============================================================================
-- 049 - RESTAURA FORMATO DA CHAVE DE IDEMPOTÊNCIA DO WHATSAPP
-- ==============================================================================
-- A 040 mudou a chave de TIPO:pedido:ID (contrato da 039) para TIPO:ID:0.
-- Recria whatsapp_enfileirar_transacional da 040 com o formato canônico.
-- A 040 também foi corrigida na fonte para instalações limpas.
-- ==============================================================================

DROP FUNCTION IF EXISTS public.whatsapp_enfileirar_transacional(text, bigint, bigint, timestamptz, jsonb);

CREATE OR REPLACE FUNCTION public.whatsapp_enfileirar_transacional(
  p_tipo TEXT,
  p_pedido_id BIGINT DEFAULT NULL,
  p_orcamento_id BIGINT DEFAULT NULL,
  p_disparar_em TIMESTAMPTZ DEFAULT NOW(),
  p_payload_extra JSONB DEFAULT '{}'::jsonb
)
RETURNS JSONB AS $$
DECLARE
  v_tpl RECORD;
  v_cli_id BIGINT;
  v_tel_raw TEXT;
  v_tel_norm TEXT;
  v_nome_cli TEXT;
  v_total NUMERIC;
  v_valor_pago NUMERIC;
  v_data_ent TEXT;
  v_hora_ent TEXT;
  v_end_ent TEXT;
  v_token_pub TEXT;
  v_link_orc TEXT;
  v_texto TEXT;
  v_payload JSONB;
  v_chave_idemp TEXT;
  v_status TEXT := 'PENDENTE';
  v_motivo_sup TEXT := NULL;
  v_comunicacao_id BIGINT;
  v_outbox_id UUID;
  v_existente RECORD;
BEGIN
  -- 1. Validação básica de entrada
  IF p_tipo IS NULL OR btrim(p_tipo) = '' THEN
    RETURN jsonb_build_object('success', false, 'error', 'TIPO_INVALIDO');
  END IF;

  IF p_pedido_id IS NULL AND p_orcamento_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'REFERENCIA_OBRIGATORIA');
  END IF;

  -- 2. Deduplicação transacional estrita (idempotência por evento)
  -- Formato canônico da 039: TIPO:pedido:ID ou TIPO:orcamento:ID
  IF p_pedido_id IS NOT NULL THEN
    v_chave_idemp := p_tipo || ':pedido:' || p_pedido_id;
  ELSE
    v_chave_idemp := p_tipo || ':orcamento:' || p_orcamento_id;
  END IF;

  SELECT id, status INTO v_existente 
  FROM public.comunicacao_whatsapp_outbox 
  WHERE chave_idempotencia = v_chave_idemp;

  IF FOUND THEN
    RETURN jsonb_build_object(
      'success', true,
      'idempotente', true,
      'outbox_id', v_existente.id,
      'status', v_existente.status
    );
  END IF;

  -- 3. Resolução dos dados de domínio
  IF p_pedido_id IS NOT NULL THEN
    SELECT 
      cliente_id_rel, telefone_cliente, nome_cliente, total, 
      to_char(data_entrega, 'DD/MM/YYYY'), hora_entrega::TEXT, endereco_entrega, valor_pago
    INTO 
      v_cli_id, v_tel_raw, v_nome_cli, v_total,
      v_data_ent, v_hora_ent, v_end_ent, v_valor_pago
    FROM public.pedidos 
    WHERE id = p_pedido_id;

    IF NOT FOUND THEN
      RETURN jsonb_build_object('success', false, 'error', 'PEDIDO_NAO_ENCONTRADO');
    END IF;
  ELSE
    SELECT 
      cliente_id, cliente_telefone, cliente_nome, total, token_publico
    INTO 
      v_cli_id, v_tel_raw, v_nome_cli, v_total, v_token_pub
    FROM public.orcamentos 
    WHERE id = p_orcamento_id;

    IF NOT FOUND THEN
      RETURN jsonb_build_object('success', false, 'error', 'ORCAMENTO_NAO_ENCONTRADO');
    END IF;
    v_link_orc := 'https://lunocadoceria.com.br/orcamento.html?t=' || COALESCE(v_token_pub, '');
  END IF;

  -- 4. Normalização do telefone e checagem de supressão (zero falha no domínio)
  v_tel_norm := public.whatsapp_normalizar_telefone_e164(v_tel_raw);

  IF v_tel_raw IS NULL OR btrim(v_tel_raw) = '' THEN
    v_status := 'SUPRIMIDO';
    v_motivo_sup := 'SEM_TELEFONE';
  ELSIF v_tel_norm IS NULL THEN
    v_status := 'SUPRIMIDO';
    v_motivo_sup := 'TELEFONE_INVALIDO';
  END IF;

  -- 5. Resolução de template versionado
  SELECT * INTO v_tpl 
  FROM public.whatsapp_templates 
  WHERE codigo = p_tipo AND ativo = true 
  ORDER BY versao DESC 
  LIMIT 1;

  IF NOT FOUND THEN
    v_status := 'SUPRIMIDO';
    v_motivo_sup := 'TEMPLATE_INDISPONIVEL';
    v_texto := 'Mensagem ' || p_tipo || ' para ' || COALESCE(v_nome_cli, 'Cliente');
    v_payload := '{}'::jsonb;
  ELSE
    -- Renderização básica das variáveis no snapshot
    v_payload := jsonb_build_object(
      'nome_cliente', COALESCE(v_nome_cli, 'Cliente'),
      'pedido_id', COALESCE(p_pedido_id::TEXT, ''),
      'orcamento_id', COALESCE(p_orcamento_id::TEXT, ''),
      'total', COALESCE(to_char(v_total, 'FM999G990D00'), '0,00'),
      'valor_pago', COALESCE(to_char(v_valor_pago, 'FM999G990D00'), '0,00'),
      'data_entrega', COALESCE(v_data_ent, ''),
      'hora_entrega', COALESCE(v_hora_ent, ''),
      'endereco_entrega', COALESCE(v_end_ent, ''),
      'link_orcamento', COALESCE(v_link_orc, ''),
      'hora_limite', '19:00'
    );

    v_texto := v_tpl.conteudo;
    v_texto := replace(v_texto, '{{nome_cliente}}', COALESCE(v_nome_cli, 'Cliente'));
    v_texto := replace(v_texto, '{{pedido_id}}', COALESCE(p_pedido_id::TEXT, ''));
    v_texto := replace(v_texto, '{{orcamento_id}}', COALESCE(p_orcamento_id::TEXT, ''));
    v_texto := replace(v_texto, '{{total}}', COALESCE(to_char(v_total, 'FM999G990D00'), '0,00'));
    v_texto := replace(v_texto, '{{valor_pago}}', COALESCE(to_char(v_valor_pago, 'FM999G990D00'), '0,00'));
    v_texto := replace(v_texto, '{{data_entrega}}', COALESCE(v_data_ent, ''));
    v_texto := replace(v_texto, '{{hora_entrega}}', COALESCE(v_hora_ent, ''));
    v_texto := replace(v_texto, '{{endereco_entrega}}', COALESCE(v_end_ent, ''));
    v_texto := replace(v_texto, '{{link_orcamento}}', COALESCE(v_link_orc, ''));
    v_texto := replace(v_texto, '{{hora_limite}}', '19:00');

    -- Merge de payload extra, se fornecido
    IF p_payload_extra IS NOT NULL AND p_payload_extra <> '{}'::jsonb THEN
      v_payload := v_payload || p_payload_extra;
    END IF;
  END IF;

  -- 6. Registra na verdade comercial comunicacoes_cliente (CRM histórico)
  INSERT INTO public.comunicacoes_cliente (
    orcamento_id, pedido_id, tipo, canal, destinatario,
    mensagem_snapshot, status, chave_idempotencia, metadata
  ) VALUES (
    p_orcamento_id,
    p_pedido_id,
    p_tipo,
    'whatsapp_automatico',
    COALESCE(v_tel_norm, v_tel_raw, 'DESCONHECIDO'),
    v_texto,
    CASE WHEN v_status = 'SUPRIMIDO' THEN 'falhou' ELSE 'gerado' END,
    v_chave_idemp,
    jsonb_build_object(
      'motivo_supressao', v_motivo_sup,
      'template_codigo', COALESCE(v_tpl.codigo, p_tipo),
      'template_versao', COALESCE(v_tpl.versao, 'v1')
    )
  )
  ON CONFLICT (chave_idempotencia) DO UPDATE SET
    updated_at = NOW()
  RETURNING id INTO v_comunicacao_id;

  -- 7. Inserção na Outbox técnica (transporte)
  INSERT INTO public.comunicacao_whatsapp_outbox (
    comunicacao_id,
    chave_idempotencia,
    cliente_id,
    pedido_id,
    orcamento_id,
    template_codigo,
    template_versao,
    categoria,
    telefone_e164_snapshot,
    mensagem_texto_snapshot,
    payload_renderizado,
    status,
    motivo_supressao,
    disparar_em,
    proxima_tentativa_em
  ) VALUES (
    v_comunicacao_id,
    v_chave_idemp,
    v_cli_id,
    p_pedido_id,
    p_orcamento_id,
    COALESCE(v_tpl.codigo, p_tipo),
    COALESCE(v_tpl.versao, '1.0'),
    COALESCE(v_tpl.categoria, 'TRANSACIONAL'),
    v_tel_norm,
    v_texto,
    v_payload,
    v_status,
    v_motivo_sup,
    COALESCE(p_disparar_em, NOW()),
    COALESCE(p_disparar_em, NOW())
  )
  RETURNING id INTO v_outbox_id;

  RETURN jsonb_build_object(
    'success', true,
    'idempotente', false,
    'outbox_id', v_outbox_id,
    'comunicacao_id', v_comunicacao_id,
    'status', v_status,
    'motivo_supressao', v_motivo_sup
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth, extensions;


REVOKE ALL ON FUNCTION public.whatsapp_enfileirar_transacional(TEXT, BIGINT, BIGINT, TIMESTAMPTZ, JSONB) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.whatsapp_enfileirar_transacional(TEXT, BIGINT, BIGINT, TIMESTAMPTZ, JSONB) TO service_role;

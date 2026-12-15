-- ==============================================================================
-- 045 - REMOVE OVERLOAD AMBÍGUO DE confirmar_pagamento_pedido
-- ==============================================================================
-- A migration 041 recriou a função com os parâmetros em outra ordem
-- (p_status antes de p_mercado_pago_payment_id), o que no PostgreSQL gera um
-- SEGUNDO overload em vez de substituir o anterior. Com os dois presentes,
-- chamadas com argumentos nomeados (PostgREST/webhook e testes) ficam
-- ambíguas: "function confirmar_pagamento_pedido(...) is not unique".
-- Mantém apenas a assinatura da 041 e remove a antiga (baseline até 010).
-- ==============================================================================

DROP FUNCTION IF EXISTS public.confirmar_pagamento_pedido(
  BIGINT,   -- p_pedido_id
  TEXT,     -- p_mercado_pago_payment_id (ordem antiga)
  TEXT,     -- p_status
  TEXT,     -- p_forma_pagamento
  NUMERIC,  -- p_valor
  TEXT      -- p_origem
);

-- A função da 041 consulta public.gateway_webhook_eventos para idempotência,
-- mas nenhuma migration criava essa tabela (em banco limpo a confirmação de
-- pagamento falhava com "relation does not exist").
CREATE TABLE IF NOT EXISTS public.gateway_webhook_eventos (
  id BIGSERIAL PRIMARY KEY,
  provider TEXT NOT NULL,
  provider_payment_id TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'RECEBIDO',
  payload JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE (provider, provider_payment_id)
);

ALTER TABLE public.gateway_webhook_eventos ENABLE ROW LEVEL SECURITY;

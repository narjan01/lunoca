-- ==============================================================================
-- 050 - ALINHA gateway_webhook_eventos DE PRODUÇÃO COM confirmar_pagamento_pedido
-- ==============================================================================
-- Em produção a tabela já existia (criada fora das migrations) com a coluna
-- status_processamento em vez de status. A 045 usou CREATE TABLE IF NOT EXISTS,
-- então não alterou a tabela existente, e a função da 041/046 quebrava em toda
-- confirmação com: column "status" does not exist (42703). Resultado: Pix
-- aprovado no Mercado Pago e pedido eternamente pendente.
-- Adiciona a coluna status e faz backfill a partir de status_processamento
-- quando ela existir (produção); em banco limpo é no-op.
-- ==============================================================================

ALTER TABLE public.gateway_webhook_eventos
  ADD COLUMN IF NOT EXISTS status TEXT NOT NULL DEFAULT 'RECEBIDO';

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'gateway_webhook_eventos'
      AND column_name = 'status_processamento'
  ) THEN
    UPDATE public.gateway_webhook_eventos
    SET status = status_processamento
    WHERE status_processamento IS NOT NULL;
  END IF;
END $$;

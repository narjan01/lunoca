-- ==============================================================================
-- 047 - COLUNAS motivo/alterado_por EM pedido_status_historico
-- ==============================================================================
-- kds_avancar_item (044) insere em pedido_status_historico usando as colunas
-- motivo/alterado_por, que nunca foram criadas (schema da 009 tem
-- usuario_id/origem/metadata). Ao concluir todos os itens no KDS a função
-- falhava: column "motivo" of relation "pedido_status_historico" does not exist.
-- Adiciona as colunas e um DEFAULT para origem (NOT NULL, omitida no INSERT).
-- ==============================================================================

ALTER TABLE public.pedido_status_historico
  ADD COLUMN IF NOT EXISTS motivo TEXT,
  ADD COLUMN IF NOT EXISTS alterado_por UUID;

ALTER TABLE public.pedido_status_historico
  ALTER COLUMN origem SET DEFAULT 'sistema';

-- ==============================================================================
-- 051 - BUCKET 'produtos' DO SUPABASE STORAGE (FOTOS DO CATÁLOGO)
-- ==============================================================================
-- O front (prepararUpload) e a function /api/upload-image sempre tentaram o
-- bucket 'produtos', mas nenhuma migration o criava (só 'pedido-referencias',
-- na 043). Sem o bucket, todo upload caía no fallback ImgBB — ou falhava com
-- 502 quando IMGBB_API_KEY não estava configurada.
-- Bucket público (foto de catálogo é pública), limite 10MB, só imagens.
-- Leitura pública; escrita apenas admin/operador (service role ignora RLS).
-- ==============================================================================

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'produtos',
  'produtos',
  true,
  10485760, -- 10MB
  ARRAY['image/jpeg', 'image/png', 'image/webp', 'image/gif']
)
ON CONFLICT (id) DO UPDATE SET
  public = EXCLUDED.public,
  file_size_limit = EXCLUDED.file_size_limit,
  allowed_mime_types = EXCLUDED.allowed_mime_types;

DROP POLICY IF EXISTS "Leitura publica de fotos de produtos" ON storage.objects;
CREATE POLICY "Leitura publica de fotos de produtos" ON storage.objects
  FOR SELECT TO PUBLIC, anon, authenticated
  USING (bucket_id = 'produtos');

DROP POLICY IF EXISTS "Equipe envia fotos de produtos" ON storage.objects;
CREATE POLICY "Equipe envia fotos de produtos" ON storage.objects
  FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'produtos' AND public.is_admin_or_operator());

DROP POLICY IF EXISTS "Equipe atualiza fotos de produtos" ON storage.objects;
CREATE POLICY "Equipe atualiza fotos de produtos" ON storage.objects
  FOR UPDATE TO authenticated
  USING (bucket_id = 'produtos' AND public.is_admin_or_operator())
  WITH CHECK (bucket_id = 'produtos' AND public.is_admin_or_operator());

DROP POLICY IF EXISTS "Equipe exclui fotos de produtos" ON storage.objects;
CREATE POLICY "Equipe exclui fotos de produtos" ON storage.objects
  FOR DELETE TO authenticated
  USING (bucket_id = 'produtos' AND public.is_admin_or_operator());

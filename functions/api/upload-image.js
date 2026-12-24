import { getCorsHeaders, handleCorsOptions } from './_cors.js';
import { verifyAuth } from './_auth.js';

export async function onRequestPost(context) {
  try {
    const { request, env } = context;
    const corsHeaders = getCorsHeaders(request, env);

    // Upload de imagens é restrito a administradores e operadores ativos
    const authResult = await verifyAuth(request, env, ['admin', 'operador']);
    if (!authResult.authorized) {
      return new Response(JSON.stringify({
        success: false,
        error: authResult.error || 'Acesso não autorizado para upload de imagens.'
      }), {
        status: authResult.status || 401,
        headers: { 'Content-Type': 'application/json', ...corsHeaders }
      });
    }

    const incomingFormData = await request.formData();
    const imageFile = incomingFormData.get('image');

    if (!imageFile || typeof imageFile !== 'object' || typeof imageFile.size !== 'number') {
      return new Response(JSON.stringify({
        success: false,
        error: 'Nenhuma imagem foi enviada no campo "image".'
      }), {
        status: 400,
        headers: { 'Content-Type': 'application/json', ...corsHeaders }
      });
    }

    // Validação de tipo/tamanho no servidor (não confia no front)
    const TIPOS_ACEITOS = { 'image/jpeg': 'jpg', 'image/png': 'png', 'image/webp': 'webp', 'image/gif': 'gif' };
    const fileExt = TIPOS_ACEITOS[(imageFile.type || '').toLowerCase()];
    if (!fileExt) {
      return new Response(JSON.stringify({
        success: false,
        error: 'Formato não aceito. Envie uma foto JPG, PNG, WebP ou GIF.'
      }), {
        status: 415,
        headers: { 'Content-Type': 'application/json', ...corsHeaders }
      });
    }
    if (imageFile.size > 10 * 1024 * 1024) {
      return new Response(JSON.stringify({
        success: false,
        error: 'Foto acima do limite de 10MB. Envie uma imagem menor.'
      }), {
        status: 413,
        headers: { 'Content-Type': 'application/json', ...corsHeaders }
      });
    }

    const supabaseUrl = env.SUPABASE_URL || 'https://xdnlkvbfaacrrhhuaxao.supabase.co';
    const serviceKey = env.SUPABASE_SERVICE_ROLE_KEY;

    // Provedor único: Supabase Storage via Service Role (bucket 'produtos',
    // migration 051). ImgBB foi aposentado em 2026-12-24: a chave antiga
    // estava exposta em arquivo legado de repo público e o upload já tinha
    // dois caminhos Supabase (direto no front + este fallback no servidor).
    if (supabaseUrl && serviceKey) {
      try {
        const fileName = `upload_${Date.now()}_${Math.random().toString(36).substring(7)}.${fileExt}`;
        const storageRes = await fetch(`${supabaseUrl}/storage/v1/object/produtos/itens/${fileName}`, {
          method: 'POST',
          headers: {
            apikey: serviceKey,
            Authorization: `Bearer ${serviceKey}`,
            'Content-Type': imageFile.type,
            'x-upsert': 'false'
          },
          body: imageFile
        });

        if (!storageRes.ok) {
          console.warn('[Upload Image] Supabase Storage recusou:', storageRes.status, await storageRes.text().catch(() => ''));
        }
        if (storageRes.ok) {
          const publicUrl = `${supabaseUrl}/storage/v1/object/public/produtos/itens/${fileName}`;
          return new Response(JSON.stringify({
            success: true,
            url: publicUrl,
            display_url: publicUrl,
            provider: 'supabase'
          }), {
            status: 200,
            headers: { 'Content-Type': 'application/json', ...corsHeaders }
          });
        }
      } catch (storageErr) {
        console.warn('[Upload Image] Tentativa via Supabase Storage falhou:', storageErr.message);
      }
    }

    return new Response(JSON.stringify({
      success: false,
      error: 'Armazenamento de imagens (Supabase Storage) indisponível no servidor. Tente novamente em instantes.'
    }), {
      status: 502,
      headers: { 'Content-Type': 'application/json', ...corsHeaders }
    });

  } catch (err) {
    const corsHeaders = getCorsHeaders(context.request, context.env);
    return new Response(JSON.stringify({
      success: false,
      error: err.message || 'Erro interno no upload de imagem.'
    }), {
      status: 500,
      headers: { 'Content-Type': 'application/json', ...corsHeaders }
    });
  }
}

export async function onRequestOptions(context) {
  return handleCorsOptions(context.request, context.env);
}

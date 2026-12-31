// ==============================================================================
// LUNOCA DOCERIA - Cloudflare Pages Function: Outbox Dispatcher E-mail (Brevo)
// ==============================================================================
// 1. Processa lotes pequenos com claim_token e lease via email_obter_proximos_envios.
// 2. Envia pela API transacional do Brevo (POST /v3/smtp/email).
// 3. Sem BREVO_API_KEY: NÃO simula envio — devolve 503 sem tocar na fila,
//    os e-mails ficam PENDENTE até a chave ser configurada.
// 4. Falha individual não aborta o lote; retry/backoff fica no banco.
// ==============================================================================

import { getCorsHeaders, handleCorsOptions } from '../_cors.js';

const REMETENTE = { email: 'pedidos@lunocadoceria.com.br', name: 'Lunoca Doceria Gourmet' };

export async function onRequestOptions(context) {
  return handleCorsOptions(context.request, context.env);
}

export async function onRequestPost(context) {
  const { request, env } = context;
  const corsHeaders = getCorsHeaders(request, env);

  // Mesmo padrão do dispatcher de WhatsApp: CRON_SECRET ou service_role.
  const authHeader = request.headers.get('Authorization') || '';
  const bearerToken = authHeader.startsWith('Bearer ') ? authHeader.slice(7).trim() : '';
  const cronSecret = env.CRON_SECRET || '';
  const serviceKey = env.SUPABASE_SERVICE_ROLE_KEY || '';

  const isAuthorized = Boolean(
    (cronSecret && bearerToken === cronSecret) ||
    (serviceKey && bearerToken === serviceKey)
  );

  if (!isAuthorized) {
    return new Response(JSON.stringify({ success: false, error: 'UNAUTHORIZED' }), {
      status: 401,
      headers: { ...corsHeaders, 'Content-Type': 'application/json' }
    });
  }

  const supabaseUrl = env.SUPABASE_URL || '';
  if (!supabaseUrl || !serviceKey) {
    return new Response(JSON.stringify({ success: false, error: 'SUPABASE_CONFIG_MISSING' }), {
      status: 500,
      headers: { ...corsHeaders, 'Content-Type': 'application/json' }
    });
  }

  // Sem chave do Brevo nada é marcado como enviado: a fila espera.
  const brevoKey = env.BREVO_API_KEY || '';
  if (!brevoKey) {
    return new Response(JSON.stringify({
      success: false,
      error: 'BREVO_API_KEY_MISSING',
      detalhe: 'Configure o secret BREVO_API_KEY no Cloudflare Pages; e-mails seguem PENDENTE na fila.'
    }), {
      status: 503,
      headers: { ...corsHeaders, 'Content-Type': 'application/json' }
    });
  }

  const rpcHeaders = {
    'Content-Type': 'application/json',
    'apikey': serviceKey,
    'Authorization': `Bearer ${serviceKey}`
  };

  try {
    const claimRes = await fetch(`${supabaseUrl}/rest/v1/rpc/email_obter_proximos_envios`, {
      method: 'POST',
      headers: rpcHeaders,
      body: JSON.stringify({ p_limite: 15, p_lease_segundos: 60 })
    });

    if (!claimRes.ok) {
      const errText = await claimRes.text();
      return new Response(JSON.stringify({ success: false, error: `CLAIM_FAILED: ${errText}` }), {
        status: 502,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' }
      });
    }

    const mensagens = await claimRes.json();
    if (!Array.isArray(mensagens) || mensagens.length === 0) {
      return new Response(JSON.stringify({ success: true, total: 0, processados: 0 }), {
        status: 200,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' }
      });
    }

    let sucessos = 0;
    let falhas = 0;

    for (const msg of mensagens) {
      const { outbox_id, claim_token, destinatario, nome_destinatario,
              assunto, corpo_html, corpo_texto, chave_idempotencia, tipo } = msg;

      try {
        const controller = new AbortController();
        const timeoutId = setTimeout(() => controller.abort(), 10000);

        const sendRes = await fetch('https://api.brevo.com/v3/smtp/email', {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            'Accept': 'application/json',
            'api-key': brevoKey
          },
          body: JSON.stringify({
            sender: REMETENTE,
            to: [{ email: destinatario, name: nome_destinatario || undefined }],
            subject: assunto,
            htmlContent: corpo_html,
            textContent: corpo_texto,
            // Rastreio/idempotência do lado do Brevo: tag + header customizado.
            tags: ['lunoca-transacional', String(tipo || '').toLowerCase()],
            headers: { 'X-Lunoca-Idempotency-Key': chave_idempotencia }
          }),
          signal: controller.signal
        });

        clearTimeout(timeoutId);

        if (!sendRes.ok) {
          const errBody = await sendRes.text();
          throw new Error(`HTTP ${sendRes.status}: ${errBody}`);
        }

        const sendData = await sendRes.json().catch(() => ({}));
        const providerId = sendData?.messageId || `brevo_${Date.now()}`;

        await fetch(`${supabaseUrl}/rest/v1/rpc/email_confirmar_envio`, {
          method: 'POST',
          headers: rpcHeaders,
          body: JSON.stringify({
            p_outbox_id: outbox_id,
            p_claim_token: claim_token,
            p_provider: 'brevo',
            p_provider_id: String(providerId)
          })
        });

        sucessos++;
      } catch (err) {
        await fetch(`${supabaseUrl}/rest/v1/rpc/email_registrar_falha`, {
          method: 'POST',
          headers: rpcHeaders,
          body: JSON.stringify({
            p_outbox_id: outbox_id,
            p_claim_token: claim_token,
            p_erro: err.message || 'Erro no envio HTTP'
          })
        });

        falhas++;
      }
    }

    return new Response(JSON.stringify({
      success: true,
      total: mensagens.length,
      sucessos,
      falhas
    }), {
      status: 200,
      headers: { ...corsHeaders, 'Content-Type': 'application/json' }
    });
  } catch (globalErr) {
    return new Response(JSON.stringify({ success: false, error: globalErr.message }), {
      status: 500,
      headers: { ...corsHeaders, 'Content-Type': 'application/json' }
    });
  }
}

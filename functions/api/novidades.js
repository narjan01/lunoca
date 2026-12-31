// ==========================================================================
// LUNOCA DOCERIA - Cloudflare Pages Function: stories ao vivo do Instagram
// --------------------------------------------------------------------------
// Decisão do Narjan (2026-12-29): seção "Novidades da Lunoca" mostra SÓ os
// stories ao vivo (últimas 24h) de @lunocadoceria, sem banco e sem copiar
// mídia. Esta função lê a Graph API server-side com o token da Página
// (secret META_PAGE_ACCESS_TOKEN no Cloudflare Pages, Produção) e devolve
// JSON enxuto para o front. O token NUNCA aparece na resposta nem em log.
//
// Limites da API: vem a mídia base do story (foto/vídeo); stickers
// interativos (enquete, caixinha, link) não funcionam no site; vídeo com
// áudio protegido pode vir sem media_url — nesse caso devolvemos a
// thumbnail + permalink e o front mostra a capa com link pro Instagram.
//
// Falha segura: secret ausente, erro da Meta ou resposta inesperada =>
// { stories: [] } com 200. O site nunca quebra por causa desta seção;
// o front esconde a seção quando a lista vem vazia.
// ==========================================================================

const GRAPH_BASE = 'https://graph.facebook.com/v21.0';
const JANELA_MS = 24 * 60 * 60 * 1000; // só stories ao vivo (< 24h)
const CACHE_SEGUNDOS = 600; // ~10 min: story novo aparece rápido sem martelar a Meta

function resposta(stories) {
  return new Response(JSON.stringify({ stories }), {
    status: 200,
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': `public, s-maxage=${CACHE_SEGUNDOS}, stale-while-revalidate=60`
    }
  });
}

/** Normaliza um item da Graph API; null se fora da janela ou sem mídia útil. */
export function normalizarStory(item, agoraMs) {
  if (!item || typeof item !== 'object') return null;
  const publicado = Date.parse(item.timestamp || '');
  if (!Number.isFinite(publicado)) return null;
  if (agoraMs - publicado >= JANELA_MS || publicado > agoraMs + 5 * 60 * 1000) return null;

  const tipo = item.media_type === 'VIDEO' ? 'video' : 'foto';
  const midia = typeof item.media_url === 'string' && item.media_url ? item.media_url : null;
  const thumb = typeof item.thumbnail_url === 'string' && item.thumbnail_url
    ? item.thumbnail_url
    : (tipo === 'foto' ? midia : null);
  // Sem mídia e sem capa o story CONTINUA na lista: o front mostra card de
  // marca clicável pro permalink (nunca card em branco, nenhum story some).

  return {
    id: String(item.id || ''),
    tipo,
    midia,
    thumb,
    link: typeof item.permalink === 'string' && item.permalink
      ? item.permalink
      : 'https://www.instagram.com/lunocadoceria/',
    publicado_em: new Date(publicado).toISOString()
  };
}

/** Filtra <24h, ordena mais novo primeiro. Exportado para teste. */
export function filtrarStories(itens, agoraMs) {
  if (!Array.isArray(itens)) return [];
  return itens
    .map((item) => normalizarStory(item, agoraMs))
    .filter(Boolean)
    .sort((a, b) => Date.parse(b.publicado_em) - Date.parse(a.publicado_em));
}

export async function onRequestGet(context) {
  const { env, request } = context;
  const token = env && env.META_PAGE_ACCESS_TOKEN;
  const igUserId = env && env.META_IG_USER_ID;
  if (!token || !igUserId) return resposta([]);

  // Cache de borda: uma leitura da Meta a cada ~10 min, não a cada visita.
  const cache = typeof caches !== 'undefined' ? caches.default : null;
  const cacheKey = new Request(new URL(request.url).origin + '/api/novidades', { method: 'GET' });
  if (cache) {
    const hit = await cache.match(cacheKey).catch(() => null);
    if (hit) return hit;
  }

  let stories = [];
  try {
    const url = `${GRAPH_BASE}/${encodeURIComponent(igUserId)}/stories` +
      '?fields=id,media_type,media_url,thumbnail_url,permalink,timestamp' +
      `&access_token=${encodeURIComponent(token)}`;
    const metaRes = await fetch(url, { headers: { Accept: 'application/json' } });
    if (metaRes.ok) {
      const dados = await metaRes.json().catch(() => null);
      stories = filtrarStories(dados && dados.data, Date.now());
    } else {
      // Log só no servidor (painel Cloudflare): motivo exato sem expor token.
      const erro = await metaRes.text().catch(() => '');
      console.error('Meta API erro:', metaRes.status, erro.slice(0, 500));
      return resposta([]); // sem cache: próxima visita tenta de novo
    }
  } catch (e) {
    console.error('Meta API exceção:', e && e.message);
    return resposta([]);
  }

  const res = resposta(stories);
  if (cache && context.waitUntil) context.waitUntil(cache.put(cacheKey, res.clone()).catch(() => {}));
  return res;
}

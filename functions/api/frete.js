// ==========================================================================
// LUNOCA DOCERIA - Cloudflare Pages Function: cotação de entrega por distância
// --------------------------------------------------------------------------
// Regra do Narjan (2026-12-24):
//   até 4 km = R$ 10 · até 8 km = R$ 15 · até 12 km = R$ 20
//   até 16 km = R$ 25 · até 20 km = R$ 30 · acima de 20 km = sem entrega
//
// Método: DISTÂNCIA ESTIMADA DE ROTA. Mede-se a linha reta (haversine) e
// aplica-se o fator de correção 1,25 antes das faixas, para aproximar a
// rota de rua (validação em João Pessoa: rota real 21–35% maior que a reta;
// Valentina 3,56 km de reta ≈ 4,80 km de rota). A rota exata exigiria um
// serviço de roteamento; os servidores públicos gratuitos (OSRM/Valhalla da
// FOSSGIS) são de demonstração, sem garantia e com uso comercial restrito,
// então não são base segura para o checkout. Para o cliente, o texto é
// "distância estimada de rota" — nunca promete rota exata. Efeito do fator:
// R$ 10 até 3,2 km em reta; limite de entrega 16 km em reta (≈ 20 km de rota).
//
// Geocodificação (nesta ordem, sempre no servidor e com cache):
//   1) Nominatim/OpenStreetMap pelo endereço completo (proxy + cache,
//      User-Agent identificando a loja, conforme a política de uso);
//   2) BrasilAPI CEP v2 (coordenadas do CEP) como reserva.
// Se nada resolver, responde erro honesto: o checkout orienta confirmar no
// WhatsApp ou escolher retirada — nunca assume R$ 10 silenciosamente.
// ==========================================================================

import { getCorsHeaders, handleCorsOptions } from './_cors.js';

export const LOJA = {
  endereco: 'R. Maria Gonçalves Barbosa, 39, Gramame, João Pessoa, PB, 58069-623, Brasil',
  cep: '58069623'
};

const USER_AGENT = 'LunocaDoceria/1.0 (+https://www.lunocadoceria.com.br)';

export const FATOR_CORRECAO_ROTA = 1.25;

/** Distância estimada de rota (km) a partir da distância em linha reta. */
export function distanciaEstimadaRotaKm(distanciaRetaKm) {
  const d = Number(distanciaRetaKm);
  if (!Number.isFinite(d) || d < 0) return null;
  return d * FATOR_CORRECAO_ROTA;
}

/** Taxa pela distância estimada de rota em km; null fora da área (> 20 km). */
export function taxaPorDistanciaKm(distanciaKm) {
  const d = Number(distanciaKm);
  if (!Number.isFinite(d) || d < 0) return null;
  if (d <= 4) return 10.00;
  if (d <= 8) return 15.00;
  if (d <= 12) return 20.00;
  if (d <= 16) return 25.00;
  if (d <= 20) return 30.00;
  return null;
}

/** Taxa a partir da distância em linha reta: aplica o fator 1,25 e as faixas. */
export function taxaPorDistanciaRetaKm(distanciaRetaKm) {
  const estimada = distanciaEstimadaRotaKm(distanciaRetaKm);
  return estimada === null ? null : taxaPorDistanciaKm(estimada);
}

/** Distância em linha reta (haversine) entre dois pontos {lat, lon}, em km. */
export function distanciaEntreKm(a, b) {
  const R = 6371.0088;
  const rad = (graus) => graus * Math.PI / 180;
  const dLat = rad(b.lat - a.lat);
  const dLon = rad(b.lon - a.lon);
  const h = Math.sin(dLat / 2) ** 2 +
    Math.cos(rad(a.lat)) * Math.cos(rad(b.lat)) * Math.sin(dLon / 2) ** 2;
  return 2 * R * Math.asin(Math.min(1, Math.sqrt(h)));
}

function coordenadaValida(lat, lon) {
  return Number.isFinite(lat) && Number.isFinite(lon) &&
    lat >= -34 && lat <= 6 && lon >= -74 && lon <= -32;
}

async function fetchComTimeout(url, opcoes = {}, ms = 6000) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), ms);
  try {
    return await fetch(url, { ...opcoes, signal: ctrl.signal });
  } finally {
    clearTimeout(timer);
  }
}

// Cache de geocodificação no edge (política do Nominatim pede cache).
// Fora do Cloudflare (testes locais) simplesmente não usa cache.
async function cacheLer(chave) {
  try {
    if (typeof caches === 'undefined' || !caches.default) return null;
    const hit = await caches.default.match(new Request(chave));
    return hit ? await hit.json() : null;
  } catch (_) { return null; }
}

async function cacheGravar(chave, valor) {
  try {
    if (typeof caches === 'undefined' || !caches.default) return;
    await caches.default.put(new Request(chave), new Response(JSON.stringify(valor), {
      headers: { 'Content-Type': 'application/json', 'Cache-Control': 'public, max-age=2592000' }
    }));
  } catch (_) { /* cache é otimização, não requisito */ }
}

async function chaveCache(texto) {
  const dados = new TextEncoder().encode(texto.toLowerCase().trim());
  const hash = await crypto.subtle.digest('SHA-256', dados);
  const hex = [...new Uint8Array(hash)].map(b => b.toString(16).padStart(2, '0')).join('');
  return 'https://lunoca.local/geocode/' + hex;
}

async function geocodificarNominatim(endereco) {
  const chave = await chaveCache('nominatim:' + endereco);
  const cacheado = await cacheLer(chave);
  if (cacheado) return cacheado;
  const url = 'https://nominatim.openstreetmap.org/search?format=jsonv2&limit=1&countrycodes=br&q=' +
    encodeURIComponent(endereco);
  const res = await fetchComTimeout(url, {
    headers: { 'User-Agent': USER_AGENT, 'Referer': 'https://www.lunocadoceria.com.br/' }
  });
  if (!res.ok) return null;
  const lista = await res.json().catch(() => null);
  const primeiro = Array.isArray(lista) ? lista[0] : null;
  if (!primeiro) return null;
  const lat = parseFloat(primeiro.lat);
  const lon = parseFloat(primeiro.lon);
  if (!coordenadaValida(lat, lon)) return null;
  const ponto = { lat, lon, fonte: 'openstreetmap' };
  await cacheGravar(chave, ponto);
  return ponto;
}

async function geocodificarCepBrasilApi(cep) {
  const limpo = String(cep || '').replace(/\D/g, '');
  if (limpo.length !== 8) return null;
  const chave = await chaveCache('brasilapi-cep:' + limpo);
  const cacheado = await cacheLer(chave);
  if (cacheado) return cacheado;
  const res = await fetchComTimeout('https://brasilapi.com.br/api/cep/v2/' + limpo, {
    headers: { 'User-Agent': USER_AGENT }
  });
  if (!res.ok) return null;
  const dados = await res.json().catch(() => null);
  const coords = dados && dados.location && dados.location.coordinates;
  if (!coords) return null;
  const lat = parseFloat(coords.latitude);
  const lon = parseFloat(coords.longitude);
  if (!coordenadaValida(lat, lon)) return null;
  const ponto = { lat, lon, fonte: 'brasilapi-cep' };
  await cacheGravar(chave, ponto);
  return ponto;
}

async function resolverPonto(endereco, cep) {
  if (endereco && endereco.trim().length >= 8) {
    try {
      const ponto = await geocodificarNominatim(endereco.trim());
      if (ponto) return ponto;
    } catch (_) { /* cai para o CEP */ }
  }
  try {
    return await geocodificarCepBrasilApi(cep);
  } catch (_) {
    return null;
  }
}

function respostaJson(corpo, status, corsHeaders) {
  return new Response(JSON.stringify(corpo), {
    status,
    headers: { 'Content-Type': 'application/json', ...corsHeaders }
  });
}

export async function onRequestPost(context) {
  const { request, env } = context;
  const corsHeaders = getCorsHeaders(request, env);
  try {
    const body = await request.json().catch(() => ({}));
    const cep = String(body.cep || '').replace(/\D/g, '');
    const rua = String(body.rua || '').trim().slice(0, 200);
    const numero = String(body.numero || '').trim().slice(0, 20);

    if (cep.length !== 8 && rua.length < 8) {
      return respostaJson({
        success: false,
        code: 'ENDERECO_INSUFICIENTE',
        error: 'Informe o CEP e o endereço completo para calcular a entrega.'
      }, 400, corsHeaders);
    }

    const enderecoDestino = [rua, numero, cep ? 'CEP ' + cep : '', 'Brasil']
      .filter(Boolean).join(', ');

    const [origem, destino] = await Promise.all([
      resolverPonto(LOJA.endereco, LOJA.cep),
      resolverPonto(enderecoDestino, cep)
    ]);

    if (!origem || !destino) {
      return respostaJson({
        success: false,
        code: 'FRETE_NAO_CALCULADO',
        error: 'Não conseguimos calcular a entrega para este endereço. Confira o CEP e o endereço, confirme pelo WhatsApp (83) 99636-4748 ou escolha a retirada no balcão.'
      }, 503, corsHeaders);
    }

    const distanciaRetaKm = distanciaEntreKm(origem, destino);
    const distanciaKm = distanciaEstimadaRotaKm(distanciaRetaKm);
    const taxa = taxaPorDistanciaKm(distanciaKm);
    const distanciaFmt = distanciaKm.toLocaleString('pt-BR', {
      minimumFractionDigits: 2, maximumFractionDigits: 2
    });

    if (taxa === null) {
      return respostaJson({
        success: true,
        entregavel: false,
        metodo: 'rota-estimada',
        distanciaKm: Number(distanciaKm.toFixed(2)),
        taxa: null,
        fonte: destino.fonte,
        mensagem: 'Este endereço fica a uma distância estimada de rota de ' + distanciaFmt + ' km da loja. Não entregamos nesta localidade: entregamos até 20 km de distância estimada de rota. Você pode escolher a retirada no balcão ou falar com a gente no WhatsApp (83) 99636-4748.'
      }, 200, corsHeaders);
    }

    return respostaJson({
      success: true,
      entregavel: true,
      metodo: 'rota-estimada',
      distanciaKm: Number(distanciaKm.toFixed(2)),
      taxa,
      fonte: destino.fonte,
      mensagem: 'Entrega calculada: distância estimada de rota de ' + distanciaFmt + ' km da loja, taxa de ' +
        taxa.toLocaleString('pt-BR', { style: 'currency', currency: 'BRL' }) + '.'
    }, 200, corsHeaders);
  } catch (err) {
    return respostaJson({
      success: false,
      code: 'FRETE_NAO_CALCULADO',
      error: 'Não conseguimos calcular a entrega agora. Confirme pelo WhatsApp (83) 99636-4748 ou escolha a retirada no balcão.'
    }, 503, corsHeaders);
  }
}

export async function onRequestOptions(context) {
  return handleCorsOptions(context.request, context.env);
}

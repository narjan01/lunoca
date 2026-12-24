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
// Geocodificação do destino (correção pós-publicação, 2026-12-24):
//   A versão anterior consultava o Nominatim com o texto cru do checkout
//   ("Rua X, Bairro - Cidade/UF, CEP 00000000, Brasil"), que retorna vazio,
//   e caía nas coordenadas da BrasilAPI CEP v2 — que são o CENTROIDE DA
//   CIDADE (o mesmo ponto para todo CEP de João Pessoa), cobrando faixa
//   errada (Valentina e Bancários cotaram idênticos: 12,34 km / R$ 25).
//   Agora:
//   1) A origem é a coordenada fixa e verificada da loja (não geocodifica).
//   2) A BrasilAPI é usada SÓ como metadado do CEP (rua/bairro/cidade/UF
//      oficiais); as coordenadas dela NUNCA são usadas como destino.
//   3) Nominatim/OpenStreetMap em cascata, sem o token "CEP" na consulta:
//      rua+número+bairro+cidade → rua oficial do CEP → rua+cidade →
//      bairro+cidade. Cada resultado é validado quanto à especificidade:
//      só aceita logradouro ou bairro (suburb/neighbourhood); centroide de
//      cidade/município é REJEITADO, nunca cobrado como se fosse endereço.
//   4) Cache só de ponto específico validado, com chave versionada (v2) —
//      os pontos genéricos cacheados pela versão anterior ficam órfãos.
//   Se nada resolver com especificidade, responde erro honesto: o checkout
//   orienta confirmar no WhatsApp ou escolher retirada — nunca assume uma
//   faixa a partir de ponto genérico.
// ==========================================================================

import { getCorsHeaders, handleCorsOptions } from './_cors.js';

export const LOJA = {
  endereco: 'R. Maria Gonçalves Barbosa, 39, Gramame, João Pessoa, PB, 58069-623, Brasil',
  cep: '58069623',
  // Coordenada verificada da loja (rua da loja no OpenStreetMap).
  // Fixa de propósito: geocodificar a origem a cada cotação era um ponto
  // de falha a mais (e dobrava as chamadas ao Nominatim).
  lat: -7.20179,
  lon: -34.88031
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

/** Minúsculas, sem acento, só letras/números/espaço — para comparar nomes. */
export function normalizarTexto(texto) {
  return String(texto || '')
    .normalize('NFD').replace(/[̀-ͯ]/g, '')
    .toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim();
}

function tokensSignificativos(texto) {
  return new Set(normalizarTexto(texto).split(' ')
    .filter(t => t.length > 2 && !['rua', 'avenida', 'de', 'da', 'do', 'das', 'dos'].includes(t)));
}

/** true se os nomes se referem ao mesmo lugar (um contém os tokens do outro). */
function nomesCompativeis(a, b) {
  const ta = tokensSignificativos(a);
  const tb = tokensSignificativos(b);
  if (!ta.size || !tb.size) return false;
  const menor = ta.size <= tb.size ? ta : tb;
  const maior = ta.size <= tb.size ? tb : ta;
  return [...menor].every(t => maior.has(t));
}

/**
 * Quebra o texto livre de endereço (checkout/admin) em partes.
 * Aceita o formato do autopreenchimento por CEP
 * ("Rua X, Bairro - Cidade/UF"), o do admin ("Rua X, 21, Bairro, Cidade/UF")
 * e texto simples ("Rua X - Bairro").
 */
export function analisarEndereco(texto) {
  let resto = String(texto || '').trim().replace(/\s+/g, ' ');
  let cidade = '';
  let uf = '';
  const mCidadeUf = resto.match(/([A-Za-zÀ-ÿ][A-Za-zÀ-ÿ ]*?)\s*\/\s*([A-Z]{2})\b/);
  if (mCidadeUf) {
    cidade = mCidadeUf[1].split(',').pop().split('-').pop().trim();
    uf = mCidadeUf[2];
    resto = (resto.slice(0, mCidadeUf.index) + resto.slice(mCidadeUf.index + mCidadeUf[0].length))
      .replace(/[\s,\-]+$/, '').trim();
  }
  const partes = resto.split(',').map(p => p.trim()).filter(Boolean);
  let logradouro = partes.shift() || '';
  // "Rua X - Bairro" sem vírgula
  if (!partes.length && logradouro.includes(' - ')) {
    const [ruaParte, bairroParte] = logradouro.split(' - ');
    logradouro = ruaParte.trim();
    if (bairroParte) partes.push(bairroParte.trim());
  }
  // Descarta número solto e CEP que tenham vindo no texto
  const bairro = partes
    .filter(p => !/^\d+[A-Za-z]?$/.test(p) && !/^cep\b/i.test(p) && !/^\d{5}-?\d{3}$/.test(p))
    .join(', ').replace(/^[-–]\s*/, '').trim();
  return { logradouro, bairro, cidade, uf };
}

/**
 * Monta as consultas da cascata (sem token "CEP", que faz o Nominatim
 * retornar vazio). dadosCep = metadado oficial do CEP (rua/bairro/cidade),
 * nunca coordenadas.
 */
export function montarConsultas({ rua, numero, bairro, cidade, uf, dadosCep }) {
  const analisado = analisarEndereco(rua);
  const logradouro = analisado.logradouro;
  const bairroFinal = bairro || analisado.bairro || (dadosCep && dadosCep.bairro) || '';
  const cidadeFinal = cidade || analisado.cidade || (dadosCep && dadosCep.cidade) || '';
  const ufFinal = uf || analisado.uf || (dadosCep && dadosCep.uf) || '';
  const ruaCep = (dadosCep && dadosCep.rua) || '';
  const bairroCep = (dadosCep && dadosCep.bairro) || bairroFinal;

  const consultas = [];
  const vistos = new Set();
  const adicionar = (tipo, partes, bairroEsperado) => {
    const q = partes.filter(Boolean).join(', ');
    const chave = normalizarTexto(q);
    if (q.length < 5 || vistos.has(chave)) return;
    vistos.add(chave);
    consultas.push({ tipo, q, bairroEsperado: bairroEsperado || '', cidadeEsperada: cidadeFinal });
  };

  if (logradouro) {
    adicionar('rua', [logradouro, numero, bairroFinal, cidadeFinal, ufFinal, 'Brasil'], bairroFinal);
  }
  if (ruaCep && normalizarTexto(ruaCep) !== normalizarTexto(logradouro)) {
    adicionar('rua', [ruaCep, numero, bairroCep, cidadeFinal, ufFinal, 'Brasil'], bairroCep);
  }
  if (logradouro && cidadeFinal) {
    adicionar('rua', [logradouro, cidadeFinal, ufFinal, 'Brasil'], bairroFinal);
  }
  if (ruaCep && cidadeFinal && normalizarTexto(ruaCep) !== normalizarTexto(logradouro)) {
    adicionar('rua', [ruaCep, cidadeFinal, ufFinal, 'Brasil'], bairroCep);
  }
  if (bairroFinal && cidadeFinal) {
    adicionar('bairro', [bairroFinal, cidadeFinal, ufFinal, 'Brasil'], bairroFinal);
  }
  return consultas;
}

const TIPOS_RUA = new Set([
  'house', 'building', 'residential', 'road', 'secondary', 'tertiary',
  'primary', 'unclassified', 'living_street', 'pedestrian', 'service'
]);
const TIPOS_BAIRRO = new Set(['suburb', 'neighbourhood', 'quarter', 'city_district']);
// Centroide genérico: NUNCA aceitar como destino (era a causa do erro).
const TIPOS_GENERICOS = new Set([
  'city', 'town', 'village', 'municipality', 'county', 'state', 'country',
  'postcode', 'administrative', 'region', 'state_district'
]);

/**
 * Escolhe, da lista do Nominatim, um resultado específico o bastante para
 * cobrar frete: logradouro (consulta de rua) ou bairro (consulta de bairro),
 * na cidade esperada. Retorna null se só houver ponto genérico.
 */
export function escolherResultadoNominatim(lista, consulta, cep) {
  if (!Array.isArray(lista)) return null;
  let melhor = null;
  for (const item of lista) {
    const lat = parseFloat(item && item.lat);
    const lon = parseFloat(item && item.lon);
    if (!coordenadaValida(lat, lon)) continue;
    const tipo = String(item.addresstype || item.type || '').toLowerCase();
    if (TIPOS_GENERICOS.has(tipo)) continue;
    const endereco = item.address || {};
    const cidadeResultado = endereco.city || endereco.town || endereco.municipality || '';
    if (consulta.cidadeEsperada && cidadeResultado &&
        !nomesCompativeis(cidadeResultado, consulta.cidadeEsperada)) continue;

    let pontos = 0;
    if (consulta.tipo === 'rua') {
      if (!TIPOS_RUA.has(tipo) && !endereco.road) continue;
      pontos += 3;
      const cepResultado = String(endereco.postcode || '').replace(/\D/g, '');
      if (cep && cepResultado && cepResultado === cep) pontos += 5;
      const bairroResultado = endereco.suburb || endereco.neighbourhood || endereco.city_district || '';
      if (consulta.bairroEsperado && bairroResultado &&
          nomesCompativeis(bairroResultado, consulta.bairroEsperado)) pontos += 3;
      else if (consulta.bairroEsperado && bairroResultado && !(cep && cepResultado === cep)) continue;
    } else {
      if (!TIPOS_BAIRRO.has(tipo)) continue;
      const nomeBairro = endereco.suburb || endereco.neighbourhood || endereco.quarter ||
        endereco.city_district || String(item.display_name || '').split(',')[0];
      if (consulta.bairroEsperado && !nomesCompativeis(nomeBairro, consulta.bairroEsperado)) continue;
      pontos += 2;
    }
    if (!melhor || pontos > melhor.pontos) {
      melhor = {
        lat, lon, pontos,
        fonte: consulta.tipo === 'rua' ? 'openstreetmap-rua' : 'openstreetmap-bairro',
        displayName: item.display_name || ''
      };
    }
  }
  return melhor;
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

// Cache no edge (a política do Nominatim pede cache). Chave VERSIONADA (v2):
// pontos genéricos gravados pela versão anterior não são mais lidos.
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
  return 'https://lunoca.local/geocode-v2/' + hex;
}

/**
 * Metadado oficial do CEP (rua/bairro/cidade/UF) via BrasilAPI.
 * As coordenadas da resposta são o centroide da cidade e são IGNORADAS
 * de propósito — usá-las como destino foi a causa da cotação errada.
 */
async function metadadosDoCep(cep) {
  const limpo = String(cep || '').replace(/\D/g, '');
  if (limpo.length !== 8) return null;
  const chave = await chaveCache('cep-meta:' + limpo);
  const cacheado = await cacheLer(chave);
  if (cacheado) return cacheado;
  const res = await fetchComTimeout('https://brasilapi.com.br/api/cep/v2/' + limpo, {
    headers: { 'User-Agent': USER_AGENT }
  });
  if (!res.ok) return null;
  const dados = await res.json().catch(() => null);
  if (!dados || (!dados.street && !dados.neighborhood && !dados.city)) return null;
  const meta = {
    rua: String(dados.street || '').trim(),
    bairro: String(dados.neighborhood || '').trim(),
    cidade: String(dados.city || '').trim(),
    uf: String(dados.state || '').trim()
  };
  await cacheGravar(chave, meta);
  return meta;
}

const esperar = (ms) => new Promise(resolve => setTimeout(resolve, ms));

async function geocodificarConsulta(consulta, cep) {
  const url = 'https://nominatim.openstreetmap.org/search?format=jsonv2&limit=5' +
    '&countrycodes=br&addressdetails=1&q=' + encodeURIComponent(consulta.q);
  const res = await fetchComTimeout(url, {
    headers: { 'User-Agent': USER_AGENT, 'Referer': 'https://www.lunocadoceria.com.br/' }
  });
  if (!res.ok) return null;
  const lista = await res.json().catch(() => null);
  return escolherResultadoNominatim(lista, consulta, cep);
}

/**
 * Resolve o destino em cascata. Só retorna ponto específico (rua/bairro);
 * se nenhuma consulta resolver, retorna null (erro honesto no handler).
 */
export async function resolverDestino({ cep, rua, numero, bairro, cidade, uf }, opcoes = {}) {
  const cepLimpo = String(cep || '').replace(/\D/g, '');
  const chaveFinal = await chaveCache(
    'destino:' + [cepLimpo, normalizarTexto(rua), String(numero || '').trim()].join('|'));
  const cacheado = await cacheLer(chaveFinal);
  if (cacheado && coordenadaValida(cacheado.lat, cacheado.lon)) return cacheado;

  let dadosCep = null;
  try { dadosCep = await metadadosDoCep(cepLimpo); } catch (_) { /* segue sem metadado */ }

  const consultas = montarConsultas({ rua, numero, bairro, cidade, uf, dadosCep });
  // Política do Nominatim: no máximo 1 requisição/segundo por aplicação.
  const intervaloMs = Number.isFinite(opcoes.intervaloMs) ? opcoes.intervaloMs : 1100;
  for (let i = 0; i < consultas.length; i++) {
    if (i > 0 && intervaloMs > 0) await esperar(intervaloMs);
    let ponto = null;
    try { ponto = await geocodificarConsulta(consultas[i], cepLimpo); } catch (_) { /* próxima */ }
    if (ponto) {
      const resultado = { lat: ponto.lat, lon: ponto.lon, fonte: ponto.fonte };
      await cacheGravar(chaveFinal, resultado);
      return resultado;
    }
  }
  return null;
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
    const bairro = String(body.bairro || '').trim().slice(0, 100);
    const cidade = String(body.cidade || '').trim().slice(0, 100);
    const uf = String(body.uf || '').trim().slice(0, 2).toUpperCase();

    if (cep.length !== 8 && rua.length < 8) {
      return respostaJson({
        success: false,
        code: 'ENDERECO_INSUFICIENTE',
        error: 'Informe o CEP e o endereço completo para calcular a entrega.'
      }, 400, corsHeaders);
    }

    const intervaloMs = env && Number.isFinite(Number(env.FRETE_NOMINATIM_INTERVALO_MS))
      ? Number(env.FRETE_NOMINATIM_INTERVALO_MS) : undefined;
    const destino = await resolverDestino(
      { cep, rua, numero, bairro, cidade, uf }, { intervaloMs });

    if (!destino) {
      return respostaJson({
        success: false,
        code: 'FRETE_NAO_CALCULADO',
        error: 'Não conseguimos calcular a entrega para este endereço. Confira o CEP e o endereço, confirme pelo WhatsApp (83) 99636-4748 ou escolha a retirada no balcão.'
      }, 503, corsHeaders);
    }

    const distanciaRetaKm = distanciaEntreKm(LOJA, destino);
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

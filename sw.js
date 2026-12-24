// ==========================================================================
// LUNOCA DOCERIA - Service Worker para PWA (Progressive Web App)
// Estratégia: HTML/CSS/JS próprios SEMPRE network-first (nunca servir CSS
// velho com HTML novo); imagens/fontes stale-while-revalidate; API, Supabase
// e Mercado Pago nunca são cacheados.
// Ao publicar mudança de front, bumpar CACHE_NAME e o ?v= no index.html.
// ==========================================================================

const CACHE_NAME = 'lunoca-cache-v20261224.1';

const PRECACHE_ASSETS = [
  '/',
  '/css/style.css?v=20261224.1',
  '/manifest.json',
  '/img/logo.jpg'
];

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(CACHE_NAME).then((cache) => {
      return cache.addAll(PRECACHE_ASSETS).catch((err) => {
        console.warn('[SW] Aviso no pré-cache:', err);
      });
    }).then(() => self.skipWaiting())
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys().then((keys) => {
      return Promise.all(
        keys.map((key) => {
          if (key !== CACHE_NAME) {
            return caches.delete(key);
          }
        })
      );
    }).then(() => self.clients.claim())
  );
});

function cachePut(request, response) {
  if (response && response.status === 200 && response.type === 'basic') {
    const clone = response.clone();
    caches.open(CACHE_NAME).then((cache) => cache.put(request, clone));
  }
  return response;
}

// Network-first: rede manda; cache só como fallback offline.
function networkFirst(event) {
  return fetch(event.request)
    .then((response) => cachePut(event.request, response))
    .catch(() => caches.match(event.request, { ignoreSearch: true }));
}

// Stale-while-revalidate: serve o cache e atualiza em segundo plano.
function staleWhileRevalidate(event) {
  return caches.match(event.request).then((cached) => {
    const fetchPromise = fetch(event.request)
      .then((response) => cachePut(event.request, response))
      .catch(() => cached);
    return cached || fetchPromise;
  });
}

self.addEventListener('fetch', (event) => {
  const url = new URL(event.request.url);

  if (!url.protocol.startsWith('http')) {
    return;
  }

  // NUNCA cachear rotas de API, Supabase, Mercado Pago ou requisições POST/PUT
  if (
    event.request.method !== 'GET' ||
    url.pathname.startsWith('/api/') ||
    url.hostname.includes('supabase.co') ||
    url.hostname.includes('mercadopago.com') ||
    url.hostname.includes('cloudflareinsights.com')
  ) {
    return;
  }

  const sameOrigin = url.origin === self.location.origin;
  const isNavigation = event.request.mode === 'navigate' || url.pathname === '/' || url.pathname === '/index.html';
  const isOwnCode = sameOrigin && /\.(?:css|js)$/.test(url.pathname);

  // HTML e código próprio: network-first para nunca misturar versões.
  if (isNavigation || isOwnCode) {
    // /index.html serve a raiz / (evita quebra com o redirect 308 do Pages)
    if (url.pathname === '/index.html') {
      event.respondWith(
        fetch('/').then((response) => cachePut('/', response))
          .catch(() => caches.match('/'))
      );
      return;
    }
    event.respondWith(networkFirst(event));
    return;
  }

  // Imagens, fontes e demais estáticos: stale-while-revalidate.
  event.respondWith(staleWhileRevalidate(event));
});

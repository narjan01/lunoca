/* ==========================================================================
   Novidades da Lunoca — stories ao vivo do Instagram (últimas 24h).
   Módulo isolado: busca /api/novidades (server-side, token nunca no front).
   Sem story ao vivo ou em erro, a seção simplesmente não aparece.
   Não toca preços, produtos, frete, checkout nem admin.
   ========================================================================== */
(function () {
  'use strict';

  if (document.querySelector('.novidades-secao')) return;

  function seloTempo(iso) {
    var diffH = (Date.now() - Date.parse(iso)) / 3600000;
    if (!isFinite(diffH) || diffH < 1) return 'agora';
    if (diffH < 24) return 'há ' + Math.floor(diffH) + 'h';
    return 'hoje';
  }

  function carregarCss() {
    if (document.querySelector('link[data-novidades-css]')) return;
    var link = document.createElement('link');
    link.rel = 'stylesheet';
    link.href = 'css/novidades.css?v=20261229.2';
    link.setAttribute('data-novidades-css', '1');
    document.head.appendChild(link);
  }

  // Story sem capa utilizável (vídeo sem thumbnail, mídia nula ou capa que
  // falha ao carregar) vira card de marca clicável — nunca card em branco.
  function marcaHtml() {
    return '<span class="novidades-marca">' +
      '<img class="novidades-marca-logo" src="img/logo.jpg" alt="">' +
      '<span class="novidades-marca-nome">Lunoca</span>' +
      '<span class="novidades-marca-cta">Ver no Instagram</span></span>';
  }
  function capaUtil(story) {
    if (story.thumb) return story.thumb;
    if (story.tipo !== 'video' && story.midia) return story.midia;
    return null; // vídeo sem thumbnail: media_url não serve como <img>
  }

  var stories = [];
  var indiceAtual = 0;
  var ultimoFoco = null;

  function fecharVisualizador() {
    var viz = document.querySelector('.novidades-visualizador');
    if (viz) viz.remove();
    document.body.classList.remove('novidades-aberto');
    document.removeEventListener('keydown', aoTeclar);
    if (ultimoFoco && ultimoFoco.focus) ultimoFoco.focus();
  }

  function mostrarNoVisualizador(viz) {
    var story = stories[indiceAtual];
    if (!story) return;
    var palco = viz.querySelector('.novidades-palco');
    palco.innerHTML = '';
    if (story.tipo === 'video' && story.midia) {
      var video = document.createElement('video');
      video.src = story.midia;
      if (story.thumb) video.poster = story.thumb;
      video.controls = true;
      video.playsInline = true;
      video.setAttribute('aria-label', 'Story em vídeo da Lunoca Doceria');
      palco.appendChild(video);
      var reduzido = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
      if (!reduzido) video.play().catch(function () { /* controles ficam disponíveis */ });
    } else if (capaUtil(story)) {
      var img = document.createElement('img');
      img.src = capaUtil(story);
      img.alt = 'Story da Lunoca Doceria';
      img.addEventListener('error', function () { palco.innerHTML = marcaHtml(); });
      palco.appendChild(img);
    } else {
      palco.innerHTML = marcaHtml();
    }
    viz.querySelector('.novidades-contador').textContent =
      (indiceAtual + 1) + ' de ' + stories.length + ' · ' + seloTempo(story.publicado_em);
    var link = viz.querySelector('.novidades-link-instagram');
    link.href = story.link || 'https://www.instagram.com/lunocadoceria/';
    viz.querySelector('.novidades-anterior').disabled = indiceAtual === 0;
    viz.querySelector('.novidades-proximo').disabled = indiceAtual === stories.length - 1;
  }

  function aoTeclar(evento) {
    if (evento.key === 'Escape') fecharVisualizador();
    if (evento.key === 'ArrowLeft' && indiceAtual > 0) {
      indiceAtual--; mostrarNoVisualizador(document.querySelector('.novidades-visualizador'));
    }
    if (evento.key === 'ArrowRight' && indiceAtual < stories.length - 1) {
      indiceAtual++; mostrarNoVisualizador(document.querySelector('.novidades-visualizador'));
    }
  }

  function abrirVisualizador(indice, origem) {
    indiceAtual = indice;
    ultimoFoco = origem || document.activeElement;
    var viz = document.createElement('div');
    viz.className = 'novidades-visualizador';
    viz.setAttribute('role', 'dialog');
    viz.setAttribute('aria-modal', 'true');
    viz.setAttribute('aria-label', 'Novidades da Lunoca — stories ao vivo');
    viz.innerHTML =
      '<button type="button" class="novidades-fechar" aria-label="Fechar">✕</button>' +
      '<button type="button" class="novidades-anterior" aria-label="Story anterior">‹</button>' +
      '<div class="novidades-palco"></div>' +
      '<button type="button" class="novidades-proximo" aria-label="Próximo story">›</button>' +
      '<div class="novidades-rodape">' +
        '<span class="novidades-contador" aria-live="polite"></span>' +
        '<a class="novidades-link-instagram" target="_blank" rel="noopener">Ver no Instagram</a>' +
      '</div>';
    document.body.appendChild(viz);
    document.body.classList.add('novidades-aberto');
    viz.querySelector('.novidades-fechar').addEventListener('click', fecharVisualizador);
    viz.querySelector('.novidades-anterior').addEventListener('click', function () {
      if (indiceAtual > 0) { indiceAtual--; mostrarNoVisualizador(viz); }
    });
    viz.querySelector('.novidades-proximo').addEventListener('click', function () {
      if (indiceAtual < stories.length - 1) { indiceAtual++; mostrarNoVisualizador(viz); }
    });
    viz.addEventListener('click', function (evento) {
      if (evento.target === viz) fecharVisualizador();
    });
    document.addEventListener('keydown', aoTeclar);
    mostrarNoVisualizador(viz);
    viz.querySelector('.novidades-fechar').focus();
  }

  function montarSecao() {
    var hero = document.querySelector('.hero-boutique');
    if (!hero || !hero.parentNode) return;
    carregarCss();

    var secao = document.createElement('section');
    secao.className = 'novidades-secao';
    secao.setAttribute('aria-label', 'Novidades da Lunoca');
    secao.innerHTML =
      '<div class="novidades-cabecalho">' +
        '<h2 class="novidades-titulo">Novidades da Lunoca</h2>' +
        '<a class="novidades-perfil" href="https://www.instagram.com/lunocadoceria/" ' +
           'target="_blank" rel="noopener">@lunocadoceria</a>' +
      '</div>' +
      '<div class="novidades-fileira" role="list"></div>';
    hero.parentNode.insertBefore(secao, hero.nextSibling);

    var fileira = secao.querySelector('.novidades-fileira');
    stories.forEach(function (story, indice) {
      var card = document.createElement('button');
      card.type = 'button';
      card.className = 'novidades-card';
      card.setAttribute('role', 'listitem');
      card.setAttribute('aria-label',
        'Abrir story ' + (story.tipo === 'video' ? 'em vídeo' : 'em foto') + ', ' + seloTempo(story.publicado_em));
      var capaUrl = capaUtil(story);
      if (capaUrl) {
        var capa = document.createElement('img');
        capa.src = capaUrl;
        capa.alt = '';
        capa.loading = 'lazy';
        capa.addEventListener('error', function () {
          card.classList.add('novidades-card-marca');
          capa.remove();
          card.insertAdjacentHTML('afterbegin', marcaHtml());
        });
        card.appendChild(capa);
      } else {
        card.classList.add('novidades-card-marca');
        card.innerHTML = marcaHtml();
      }
      var selo = document.createElement('span');
      selo.className = 'novidades-selo';
      selo.textContent = seloTempo(story.publicado_em);
      card.appendChild(selo);
      if (story.tipo === 'video') {
        var play = document.createElement('span');
        play.className = 'novidades-play';
        play.setAttribute('aria-hidden', 'true');
        play.textContent = '▶';
        card.appendChild(play);
      }
      card.addEventListener('click', function () { abrirVisualizador(indice, card); });
      fileira.appendChild(card);
    });
  }

  fetch('/api/novidades', { headers: { Accept: 'application/json' } })
    .then(function (res) { return res.ok ? res.json() : null; })
    .then(function (dados) {
      stories = (dados && Array.isArray(dados.stories)) ? dados.stories : [];
      if (stories.length > 0) montarSecao(); // vazia = seção não aparece
    })
    .catch(function () { /* sem novidades: página segue como está */ });
})();

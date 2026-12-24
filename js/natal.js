/* ==========================================================================
   Tema de Natal TEMPORÁRIO da Lunoca (2026) — módulo sazonal isolado.
   Ativo só de 01/12/2026 a 26/12/2026 23:59:59 (America/Sao_Paulo).
   Fora da janela: não carrega CSS, não cria DOM, não desenha neve.
   Para remover de vez: apagar js/natal.js + css/natal.css e a tag
   <script defer src="js/natal.js..."> do index.html.
   Não toca preços, produtos, frete, checkout nem admin.
   ========================================================================== */
(function () {
  'use strict';

  var NATAL_INICIO = '2026-12-01T00:00:00-03:00';
  var NATAL_FIM = '2026-12-26T23:59:59-03:00'; // desliga sozinho depois disso

  var agora = Date.now();
  if (agora < Date.parse(NATAL_INICIO) || agora > Date.parse(NATAL_FIM)) return;
  if (document.querySelector('.natal-faixa')) return;

  function montar() {
    if (document.querySelector('.natal-faixa')) return;
    document.body.classList.add('natal-ativo');

    // Faixa no topo, acima do header
    var faixa = document.createElement('div');
    faixa.className = 'natal-faixa';
    faixa.setAttribute('role', 'note');
    faixa.innerHTML =
      '<span class="natal-faixa-titulo">🎄 Feliz Natal!</span>' +
      '<span class="natal-faixa-texto">Fechado no feriado de <strong>25/12</strong> · ' +
      'voltamos <strong>sábado, 26/12, das 9h às 16h</strong></span>';
    var header = document.querySelector('header');
    if (header && header.parentNode) header.parentNode.insertBefore(faixa, header);
    else document.body.insertBefore(faixa, document.body.firstChild);

    // Luzinhas decorativas no rodapé do header
    if (header) {
      var luzes = document.createElement('div');
      luzes.className = 'natal-luzinhas';
      luzes.setAttribute('aria-hidden', 'true');
      var qtd = Math.max(12, Math.min(36, Math.floor(window.innerWidth / 36)));
      for (var i = 0; i < qtd; i++) luzes.appendChild(document.createElement('span'));
      header.appendChild(luzes);
    }

    // Guirlanda discreta no topo do hero
    var hero = document.querySelector('.hero-boutique');
    if (hero) {
      var guirlanda = document.createElement('div');
      guirlanda.className = 'natal-guirlanda';
      guirlanda.setAttribute('aria-hidden', 'true');
      hero.insertBefore(guirlanda, hero.firstChild);
    }

    iniciarNeve();
  }

  function iniciarNeve() {
    // Respeita quem prefere menos movimento: sem neve.
    if (window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches) return;

    var canvas = document.createElement('canvas');
    canvas.className = 'natal-neve';
    canvas.setAttribute('aria-hidden', 'true');
    document.body.appendChild(canvas);
    var ctx = canvas.getContext('2d');
    if (!ctx) { canvas.remove(); return; }

    var flocos = [];
    var raf = null;

    function dimensionar() {
      canvas.width = window.innerWidth;
      canvas.height = window.innerHeight;
      // Poucos flocos: leve no celular, sem travar a rolagem.
      var total = Math.max(18, Math.min(55, Math.floor(window.innerWidth / 24)));
      flocos = [];
      for (var i = 0; i < total; i++) {
        flocos.push({
          x: Math.random() * canvas.width,
          y: Math.random() * canvas.height,
          r: 1 + Math.random() * 2.2,
          v: 0.35 + Math.random() * 0.75,
          balanco: Math.random() * Math.PI * 2,
          vb: 0.004 + Math.random() * 0.01
        });
      }
    }

    function desenhar() {
      ctx.clearRect(0, 0, canvas.width, canvas.height);
      ctx.fillStyle = 'rgba(255,255,255,0.85)';
      for (var i = 0; i < flocos.length; i++) {
        var f = flocos[i];
        f.y += f.v;
        f.balanco += f.vb;
        f.x += Math.sin(f.balanco) * 0.35;
        if (f.y > canvas.height + 4) { f.y = -4; f.x = Math.random() * canvas.width; }
        if (f.x > canvas.width + 4) f.x = -4;
        if (f.x < -4) f.x = canvas.width + 4;
        ctx.beginPath();
        ctx.arc(f.x, f.y, f.r, 0, Math.PI * 2);
        ctx.fill();
      }
      raf = window.requestAnimationFrame(desenhar);
    }

    dimensionar();
    desenhar();
    window.addEventListener('resize', dimensionar, { passive: true });
    document.addEventListener('visibilitychange', function () {
      if (document.hidden) {
        if (raf) window.cancelAnimationFrame(raf);
        raf = null;
      } else if (!raf) {
        desenhar();
      }
    });
  }

  // CSS só dentro da janela: fora dela o arquivo nem é baixado.
  var link = document.createElement('link');
  link.rel = 'stylesheet';
  link.href = 'css/natal.css?v=20261224.1';
  var montou = false;
  var montarUmaVez = function () { if (!montou) { montou = true; montar(); } };
  link.onload = montarUmaVez;
  link.onerror = montarUmaVez;
  document.head.appendChild(link);
  window.setTimeout(montarUmaVez, 900); // não trava o tema se o CSS demorar
})();

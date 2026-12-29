/* ==========================================================================
   Tema de Feliz Ano Novo 2027 TEMPORÁRIO da Lunoca — módulo sazonal isolado.
   Ativo só de 29/12/2026 a 02/01/2027 23:59:59 (America/Sao_Paulo).
   Fora da janela: não carrega CSS, não cria DOM, não desenha fogos.
   Substitui o tema de Natal 2026 (removido neste mesmo PR).
   Para remover de vez: apagar js/ano-novo.js + css/ano-novo.css e a tag
   <script defer src="js/ano-novo.js..."> do index.html.
   Não toca preços, produtos, frete, checkout nem admin.
   ========================================================================== */
(function () {
  'use strict';

  var ANO_NOVO_INICIO = '2026-12-29T00:00:00-03:00';
  var ANO_NOVO_FIM = '2027-01-02T23:59:59-03:00'; // desliga sozinho depois disso
  var VIRADA = '2027-01-01T00:00:00-03:00'; // contagem regressiva até aqui

  var agora = Date.now();
  if (agora < Date.parse(ANO_NOVO_INICIO) || agora > Date.parse(ANO_NOVO_FIM)) return;
  if (document.querySelector('.ano-novo-faixa')) return;

  function textoContagem() {
    var falta = Date.parse(VIRADA) - Date.now();
    if (falta <= 0) return '2027 chegou! Que seja um ano doce ✨';
    var minutosTotal = Math.floor(falta / 60000);
    var dias = Math.floor(minutosTotal / 1440);
    var horas = Math.floor((minutosTotal % 1440) / 60);
    var minutos = minutosTotal % 60;
    var partes = [];
    if (dias > 0) partes.push(dias + 'd');
    if (horas > 0 || dias > 0) partes.push(horas + 'h');
    partes.push(minutos + 'm');
    return 'Faltam ' + partes.join(' ') + ' para 2027';
  }

  function montar() {
    if (document.querySelector('.ano-novo-faixa')) return;
    document.body.classList.add('ano-novo-ativo');

    // Faixa no topo, acima do header
    var faixa = document.createElement('div');
    faixa.className = 'ano-novo-faixa';
    faixa.setAttribute('role', 'note');
    faixa.innerHTML =
      '<span class="ano-novo-faixa-titulo">✨ Feliz Ano Novo 2027!</span>' +
      '<span class="ano-novo-contagem"></span>' +
      '<span class="ano-novo-faixa-texto">Fechado no feriado de <strong>01/01</strong> · ' +
      'voltamos <strong>sábado, 02/01, das 9h às 16h</strong></span>';
    var header = document.querySelector('header');
    if (header && header.parentNode) header.parentNode.insertBefore(faixa, header);
    else document.body.insertBefore(faixa, document.body.firstChild);

    // Contagem regressiva discreta (atualiza a cada 20s; após a virada vira saudação)
    var contagem = faixa.querySelector('.ano-novo-contagem');
    var atualizarContagem = function () {
      if (contagem) contagem.textContent = textoContagem();
    };
    atualizarContagem();
    window.setInterval(atualizarContagem, 20000);

    // Brilhos decorativos no rodapé do header
    if (header) {
      var brilhos = document.createElement('div');
      brilhos.className = 'ano-novo-brilhos';
      brilhos.setAttribute('aria-hidden', 'true');
      var qtd = Math.max(12, Math.min(36, Math.floor(window.innerWidth / 36)));
      for (var i = 0; i < qtd; i++) brilhos.appendChild(document.createElement('span'));
      header.appendChild(brilhos);
    }

    // Fileira de estrelas douradas/prateadas no topo do hero
    var hero = document.querySelector('.hero-boutique');
    if (hero) {
      var estrelas = document.createElement('div');
      estrelas.className = 'ano-novo-estrelas';
      estrelas.setAttribute('aria-hidden', 'true');
      hero.insertBefore(estrelas, hero.firstChild);
    }

    iniciarFogos();
  }

  function iniciarFogos() {
    // Respeita quem prefere menos movimento: sem fogos/confete.
    if (window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches) return;

    var canvas = document.createElement('canvas');
    canvas.className = 'ano-novo-fogos';
    canvas.setAttribute('aria-hidden', 'true');
    document.body.appendChild(canvas);
    var ctx = canvas.getContext('2d');
    if (!ctx) { canvas.remove(); return; }

    var CORES = ['255,209,102', '212,163,115', '255,233,184', '226,232,240', '252,165,183'];
    var particulas = [];
    var raf = null;
    var ultimoEstouro = 0;

    function dimensionar() {
      canvas.width = window.innerWidth;
      canvas.height = window.innerHeight;
    }

    function estourar(tempo) {
      // Um estouro leve a cada ~2,8s, com teto de partículas (celular leve).
      if (tempo - ultimoEstouro < 2800 || particulas.length > 140) return;
      ultimoEstouro = tempo;
      var cx = canvas.width * (0.15 + Math.random() * 0.7);
      var cy = canvas.height * (0.08 + Math.random() * 0.3);
      var cor = CORES[Math.floor(Math.random() * CORES.length)];
      var total = 22 + Math.floor(Math.random() * 14);
      for (var i = 0; i < total; i++) {
        var angulo = (Math.PI * 2 * i) / total + Math.random() * 0.25;
        var velocidade = 0.7 + Math.random() * 1.7;
        particulas.push({
          x: cx, y: cy,
          vx: Math.cos(angulo) * velocidade,
          vy: Math.sin(angulo) * velocidade,
          vida: 1,
          decaimento: 0.008 + Math.random() * 0.01,
          r: 1 + Math.random() * 1.6,
          cor: cor
        });
      }
    }

    function desenhar(tempo) {
      ctx.clearRect(0, 0, canvas.width, canvas.height);
      estourar(tempo || 0);
      for (var i = particulas.length - 1; i >= 0; i--) {
        var p = particulas[i];
        p.x += p.vx;
        p.y += p.vy;
        p.vy += 0.022; // gravidade suave: confete dourado caindo
        p.vx *= 0.985;
        p.vida -= p.decaimento;
        if (p.vida <= 0 || p.y > canvas.height + 6) { particulas.splice(i, 1); continue; }
        ctx.fillStyle = 'rgba(' + p.cor + ',' + (0.85 * p.vida).toFixed(3) + ')';
        ctx.beginPath();
        ctx.arc(p.x, p.y, p.r, 0, Math.PI * 2);
        ctx.fill();
      }
      raf = window.requestAnimationFrame(desenhar);
    }

    dimensionar();
    desenhar(0);
    window.addEventListener('resize', dimensionar, { passive: true });
    document.addEventListener('visibilitychange', function () {
      if (document.hidden) {
        if (raf) window.cancelAnimationFrame(raf);
        raf = null;
      } else if (!raf) {
        desenhar(0);
      }
    });
  }

  // CSS só dentro da janela: fora dela o arquivo nem é baixado.
  var link = document.createElement('link');
  link.rel = 'stylesheet';
  link.href = 'css/ano-novo.css?v=20261229.1';
  var montou = false;
  var montarUmaVez = function () { if (!montou) { montou = true; montar(); } };
  link.onload = montarUmaVez;
  link.onerror = montarUmaVez;
  document.head.appendChild(link);
  window.setTimeout(montarUmaVez, 900); // não trava o tema se o CSS demorar
})();

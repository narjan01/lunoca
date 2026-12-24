// ==========================================================================
// LUNOCA DOCERIA - Módulo de Carrinho Interativo com Controle de Quantidades
// ==========================================================================

function atualizarBotaoCarrinho() {
  if (!Array.isArray(carrinho)) carrinho = [];

  let totalValor = 0;
  let totalItens = 0;

  for (let i = 0; i < carrinho.length; i++) {
    const item = carrinho[i];
    const qtd = Math.max(1, parseInt(item.quantidade || 1, 10));
    item.quantidade = qtd;
    const preco = parseFloat(item.preco || 0);
    totalValor += preco * qtd;
    totalItens += qtd;
  }

  // Atualiza botão flutuante inferior
  const qtdEl = document.getElementById('qtd-carrinho');
  const valorBtnEl = document.getElementById('valor-btn-carrinho');
  const totalEl = document.getElementById('total-carrinho');
  const btnFlutuante = document.getElementById('btn-ver-carrinho');

  if (qtdEl) qtdEl.innerText = totalItens;
  const totalFmt = typeof formatarBRL === 'function' ? formatarBRL(totalValor) : `R$ ${totalValor.toFixed(2).replace('.', ',')}`;
  if (valorBtnEl) valorBtnEl.innerText = totalFmt;
  const subtotalEl = document.getElementById('subtotal-carrinho');
  if (subtotalEl) subtotalEl.innerText = totalFmt;
  // O total final (com/sem entrega) é recalculado por recalcularTotalCheckout;
  // sem essa função, cai para o subtotal.
  if (typeof recalcularTotalCheckout === 'function') recalcularTotalCheckout();
  else if (totalEl) totalEl.innerText = totalFmt;

  if (btnFlutuante) {
    btnFlutuante.style.display = totalItens > 0 ? 'flex' : 'none';
  }

  // Atualiza badge no ícone do header se existir
  const badgeHeader = document.getElementById('badge-header-carrinho');
  if (badgeHeader) {
    if (totalItens > 0) {
      badgeHeader.style.display = 'inline-flex';
      badgeHeader.innerText = totalItens;
    } else {
      badgeHeader.style.display = 'none';
    }
  }

  return { totalValor, totalItens };
}

function renderizarItensCheckout() {
  const container = document.getElementById('itens-carrinho');
  if (!container) return;

  if (!Array.isArray(carrinho) || carrinho.length === 0) {
    container.innerHTML = `
      <div style="text-align:center; padding: 25px 10px; color:#888;">
        <i class="fa-solid fa-basket-shopping" style="font-size:38px; color:#d8b4f8; margin-bottom:12px; display:block;"></i>
        <p style="margin: 0 0 14px 0; font-size:14px; font-weight:500;">Seu carrinho está vazio.</p>
        <button class="btn-outline" onclick="mostrarTela('menu-section')" style="font-size:13px; padding: 8px 16px;">
          <i class="fa-solid fa-cake-candles"></i> Ver Cardápio de Doces
        </button>
      </div>
    `;
    const btnConfirmar = document.getElementById('btn-confirmar-checkout');
    if (btnConfirmar) btnConfirmar.disabled = true;
    const formCardVazio = document.getElementById('checkout-form-card');
    if (formCardVazio) formCardVazio.style.display = 'none';
    return;
  }

  const btnConfirmar = document.getElementById('btn-confirmar-checkout');
  if (btnConfirmar) btnConfirmar.disabled = false;
  const formCard = document.getElementById('checkout-form-card');
  if (formCard) formCard.style.display = '';

  let html = '<div class="cart-items-list">';
  for (let i = 0; i < carrinho.length; i++) {
    const item = carrinho[i];
    const qtd = Math.max(1, parseInt(item.quantidade || 1, 10));
    const precoUnit = parseFloat(item.preco || 0);
    const subtotal = precoUnit * qtd;

    const nomeSeguro = typeof escapeHTML === 'function'
      ? escapeHTML(item.nome)
      : String(item.nome || 'Doce').replace(/[&<>'"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', "'": '&#39;', '"': '&quot;' }[c]));

    const imgUrl = item.img ? (typeof escapeHTML === 'function' ? escapeHTML(item.img) : item.img) : 'img/logo.jpg';

    let resumoPersonalizacaoHtml = '';
    if (item.personalizacoes && typeof item.personalizacoes === 'object' && Object.keys(item.personalizacoes).length > 0) {
      const pzEntries = Object.entries(item.personalizacoes);
      const detalhes = pzEntries.map(([k, v]) => {
        if (Array.isArray(v)) {
          if (v.length > 0 && v[0]?.storage_path) {
            return `📷 ${v.length} foto(s)`;
          }
          return `${k}: ${v.join(', ')}`;
        }
        if (k === 'observacoes') return `Obs.: ${v}`;
        return `${k}: ${/^#[0-9a-f]{6}$/i.test(String(v)) ? 'cor personalizada' : v}`;
      }).join(' • ');

      resumoPersonalizacaoHtml = `
        <div style="font-size:11px; color:#be185d; background:#fdf2f8; border:1px solid #fce7f3; border-radius:6px; padding:2px 6px; margin:3px 0; max-width:260px; line-height:1.2;">
          <i class="fa-solid fa-wand-magic-sparkles"></i> ${typeof escapeHTML === 'function' ? escapeHTML(detalhes) : detalhes}
        </div>
      `;
    }

    html += `
      <div class="cart-item-row" data-index="${i}">
        <img src="${imgUrl}" class="cart-item-img" alt="${nomeSeguro}" loading="lazy" onerror="this.onerror=null;this.src='img/logo.jpg';">
        <div class="cart-item-info">
          <div class="cart-item-title">${nomeSeguro}</div>
          ${resumoPersonalizacaoHtml}
          <div class="cart-item-price">${typeof formatarBRL === 'function' ? formatarBRL(precoUnit) : 'R$ ' + precoUnit.toFixed(2).replace('.', ',')} un</div>
        </div>
        <div class="cart-item-controls">
          <button type="button" class="btn-qty" onclick="alterarQuantidade(${i}, -1)" title="Diminuir quantidade">
            <i class="fa-solid fa-minus"></i>
          </button>
          <span class="cart-qty-value">${qtd}</span>
          <button type="button" class="btn-qty" onclick="alterarQuantidade(${i}, 1)" title="Aumentar quantidade">
            <i class="fa-solid fa-plus"></i>
          </button>
        </div>
        <div class="cart-item-subtotal">
          ${typeof formatarBRL === 'function' ? formatarBRL(subtotal) : 'R$ ' + subtotal.toFixed(2).replace('.', ',')}
        </div>
        <button type="button" class="btn-remove-item" onclick="removerItemCarrinho(${i})" title="Remover doce do carrinho">
          <i class="fa-solid fa-trash-can"></i>
        </button>
      </div>
    `;
  }
  html += '</div>';

  container.innerHTML = html;
}

function alterarQuantidade(index, delta) {
  if (!carrinho[index]) return;

  const item = carrinho[index];
  const prodRef = Array.isArray(produtos) ? produtos.find(p => String(p.id) === String(item.id)) : null;

  if (delta > 0 && prodRef && prodRef.controlar_estoque !== false && prodRef.estoque_qtd != null) {
    const totalMesmoProd = carrinho
      .filter(it => String(it.id) === String(item.id))
      .reduce((s, it) => s + (parseInt(it.quantidade, 10) || 1), 0);
    if (totalMesmoProd + delta > prodRef.estoque_qtd) {
      mostrarToast(`Quantidade máxima disponível para "${prodRef.nome}" é ${prodRef.estoque_qtd} unidade(s).`, 'info');
      return;
    }
  }

  const novaQtd = (parseInt(carrinho[index].quantidade || 1, 10)) + delta;
  if (novaQtd <= 0) {
    removerItemCarrinho(index);
    return;
  }

  carrinho[index].quantidade = novaQtd;
  salvarCarrinhoLocal();
  atualizarBotaoCarrinho();
  renderizarItensCheckout();
  if (typeof recalcularTotalCheckout === 'function') recalcularTotalCheckout();
}

function removerItemCarrinho(index) {
  if (!carrinho[index]) return;
  carrinho.splice(index, 1);
  // Toast antigo de "adicionado" não pode ficar sobre o carrinho atualizado
  document.getElementById('toast-container-global')?.replaceChildren();
  salvarCarrinhoLocal();
  atualizarBotaoCarrinho();
  renderizarItensCheckout();
  if (typeof recalcularTotalCheckout === 'function') recalcularTotalCheckout();
}

function irParaCheckout() {
  if (!carrinho || carrinho.length === 0) {
    mostrarToast("Seu carrinho está vazio! Adicione deliciosos doces antes de continuar.", 'aviso');
    mostrarTela('menu-section');
    return;
  }

  mostrarTela('checkout-section');
  renderizarItensCheckout();

  // Pré-preenche dados do usuário logado
  if (usuarioAtual && usuarioAtual.nivel !== 'visitante') {
    const nomeInput = document.getElementById('checkout-nome');
    if (nomeInput && usuarioAtual.nome && !nomeInput.value) nomeInput.value = usuarioAtual.nome;

    const zapInput = document.getElementById('checkout-whatsapp');
    if (zapInput && usuarioAtual.telefone && !zapInput.value) zapInput.value = usuarioAtual.telefone;

    const cpfInput = document.getElementById('checkout-cpf');
    if (cpfInput && usuarioAtual.cpf && !cpfInput.value) cpfInput.value = usuarioAtual.cpf;

    const cepInput = document.getElementById('checkout-cep');
    if (cepInput && usuarioAtual.cep && !cepInput.value) cepInput.value = usuarioAtual.cep;

    const ruaInput = document.getElementById('checkout-rua');
    if (ruaInput && usuarioAtual.endereco && !ruaInput.value) ruaInput.value = usuarioAtual.endereco;

    const numInput = document.getElementById('checkout-numero');
    if (numInput && usuarioAtual.numero && !numInput.value) numInput.value = usuarioAtual.numero;

    const compInput = document.getElementById('checkout-complemento');
    if (compInput && usuarioAtual.complemento && !compInput.value) compInput.value = usuarioAtual.complemento;

    const endInput = document.getElementById('endereco-checkout');
    if (endInput && usuarioAtual.endereco && !endInput.value) {
      let enderecoCompleto = usuarioAtual.endereco;
      if (usuarioAtual.numero) enderecoCompleto += ', ' + usuarioAtual.numero;
      if (usuarioAtual.complemento) enderecoCompleto += ' (' + usuarioAtual.complemento + ')';
      if (usuarioAtual.cep) enderecoCompleto += ' - CEP: ' + usuarioAtual.cep;
      endInput.value = enderecoCompleto;
    }
  } else {
    // Pré-preenche dados de compras anteriores como visitante (Guest Checkout)
    try {
      const guestSalvo = localStorage.getItem('lunoca_guest_data');
      if (guestSalvo) {
        const g = JSON.parse(guestSalvo);
        if (g.nome && document.getElementById('checkout-nome') && !document.getElementById('checkout-nome').value) {
          document.getElementById('checkout-nome').value = g.nome;
        }
        if (g.whatsapp && document.getElementById('checkout-whatsapp') && !document.getElementById('checkout-whatsapp').value) {
          document.getElementById('checkout-whatsapp').value = g.whatsapp;
        }
        if (g.cpf && document.getElementById('checkout-cpf') && !document.getElementById('checkout-cpf').value) {
          document.getElementById('checkout-cpf').value = g.cpf;
        }
      }
    } catch (_) {}
  }

  if (typeof recalcularTotalCheckout === 'function') {
    recalcularTotalCheckout();
  }
  if (typeof modalidadePedidoAtual !== 'undefined' && modalidadePedidoAtual === 'entrega' &&
      typeof calcularFreteCheckout === 'function') {
    calcularFreteCheckout();
  }
}

function salvarCarrinhoLocal() {
  try {
    localStorage.setItem('lunoca_carrinho', JSON.stringify(carrinho));
  } catch (e) {
    console.warn('Erro ao salvar carrinho no localStorage:', e);
  }
}

function carregarCarrinhoLocal() {
  const carrinhoSalvo = localStorage.getItem('lunoca_carrinho');
  if (carrinhoSalvo) {
    try {
      const parsed = JSON.parse(carrinhoSalvo);
      carrinho = Array.isArray(parsed) ? parsed : [];
    } catch (e) {
      carrinho = [];
    }
  }
  atualizarBotaoCarrinho();
}

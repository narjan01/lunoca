// ==========================================================================
// LUNOCA DOCERIA - Módulo de Checkout Transparente Mercado Pago
// 100% no próprio site (Sem redirecionamentos)
// ==========================================================================

const MP_STORAGE_KEY = 'lunoca_mercadopago_config';

function getMercadoPagoConfig() {
  if (window.MercadoPagoPlugin) {
    return window.MercadoPagoPlugin.getConfig();
  }
  try {
    const raw = localStorage.getItem(MP_STORAGE_KEY);
    if (raw) return JSON.parse(raw);
  } catch (e) {}
  return {
    publicKey: '',
    chavePixFallback: 'lunocadoceria@gmail.com',
    modoTransparente: true
  };
}

function salvarMercadoPagoConfig(cfg) {
  if (window.MercadoPagoPlugin) {
    return window.MercadoPagoPlugin.saveConfig(cfg);
  }
  try {
    localStorage.setItem(MP_STORAGE_KEY, JSON.stringify(cfg));
    return true;
  } catch (e) {
    return false;
  }
}


// Carregamento sob demanda do SDK + plugin do Mercado Pago (só no checkout,
// para não pesar a navegação no cardápio). Falha de rede vira erro tratável.
let _mpCarregamento = null;
function carregarScriptMP(src) {
  return new Promise((resolve, reject) => {
    const s = document.createElement('script');
    s.src = src;
    s.onload = resolve;
    s.onerror = () => reject(new Error('Falha ao carregar ' + src));
    document.head.appendChild(s);
  });
}
function carregarMercadoPago() {
  if (window.MercadoPagoPlugin) return Promise.resolve(window.MercadoPagoPlugin);
  if (!_mpCarregamento) {
    _mpCarregamento = (async () => {
      if (typeof window.MercadoPago === 'undefined') {
        await carregarScriptMP('https://sdk.mercadopago.com/js/v2');
      }
      await carregarScriptMP('js/mercadopago-plugin.js?v=2.9.6');
      if (!window.MercadoPagoPlugin) throw new Error('Plugin do Mercado Pago não inicializou.');
      return window.MercadoPagoPlugin;
    })().catch((err) => { _mpCarregamento = null; throw err; });
  }
  return _mpCarregamento;
}

// Iniciar Checkout Transparente após finalizar o pedido
async function iniciarPagamentoMercadoPago(pedidoId, total, itens, forma, clienteCustom, checkoutToken, expiresAt) {
  const token = checkoutToken || (typeof localStorage !== 'undefined' ? localStorage.getItem('lunoca_checkout_token_' + pedidoId) : null) || null;
  const orderData = {
    pedidoId: pedidoId,
    total: total,
    items: itens,
    forma: forma,
    checkoutToken: token,
    // Prazo de pagamento vindo do servidor (criar_pedido.expires_at). Sem ele: texto neutro, nunca um valor fixo.
    expiresAt: expiresAt || (typeof localStorage !== 'undefined' ? localStorage.getItem('lunoca_checkout_expires_' + pedidoId) : null) || null,
    cliente: {
      nome: clienteCustom?.nome || (window.usuarioAtual && window.usuarioAtual.nome) || 'Cliente Lunoca',
      email: clienteCustom?.email || (window.usuarioAtual && window.usuarioAtual.email) || 'cliente@lunocadoceria.com.br',
      cpf: clienteCustom?.cpf || (window.usuarioAtual && window.usuarioAtual.cpf) || ''
    }
  };

  try {
    const plugin = await carregarMercadoPago();
    await plugin.iniciarCheckoutTransparente(orderData);
  } catch (err) {
    console.error('Erro ao carregar módulo de pagamento:', err);
    if (typeof mostrarToast === 'function') {
      mostrarToast('Erro ao carregar o pagamento. Verifique sua conexão e tente novamente pelo seu pedido.', 'erro');
    }
  }
}

function fecharModalMP() {
  if (window.MercadoPagoPlugin && typeof window.MercadoPagoPlugin.closeModal === 'function') {
    window.MercadoPagoPlugin.closeModal();
  }
  const modal = document.getElementById('modal-pagamento-mp');
  if (modal) {
    modal.classList.remove('active');
    modal.style.display = 'none';
  }
}

function copiarTexto(txt, msgSucesso) {
  navigator.clipboard.writeText(txt).then(() => {
    if (typeof mostrarToast === 'function') mostrarToast(msgSucesso || 'Copiado para a área de transferência!', 'sucesso');
  }).catch(() => {
    prompt('Copie o texto abaixo:', txt);
  });
}

(() => {
  'use strict';

  const root = document.documentElement;
  const mode = new URLSearchParams(location.search).get('mode');
  if (mode === 'desktop') {
    location.replace(new URL('../astraclient.html?mode=desktop', location.href));
    return;
  }

  // Phones and tablets get the landscape-only layout from the first paint.
  // Same test as device-redirect.js; a desktop browser that opens this page
  // with ?mode=mobile keeps its normal window behaviour.
  const handheld = /Android|iPhone|iPad|iPod/i.test(navigator.userAgent) ||
    (/Mac/i.test(navigator.platform) && navigator.maxTouchPoints > 1);
  if (handheld) root.dataset.astraHandheld = '';

  // Web options (performance diagnostics, data check, forget login) are a
  // development tool. bootstrap.js records whether the build still carries the
  // 'development' engine stamp (tools/mobile_release.cjs replaces it); a
  // deployment can also opt in with devTools: true in its trusted config.js.
  window.AstraDevTools = {
    enabled: () => window.ASTRA_DEVELOPMENT_BUILD === true || window.ASTRA_CONFIG?.devTools === true
  };

  // Restore preferred joystick side before first paint
  try {
    const savedSide = localStorage.getItem('astra-mobile-v4-joystick-side');
    if (savedSide === 'right' || savedSide === 'left') {
      root.dataset.joystickSide = savedSide;
    }
  } catch (_) {}

  // Synchronous command bridge from Lua (g_window.setTitle('ASTRA_MOBILE_CMD:...'))
  // Runs synchronously inside the canvas click/touch gesture so browser fullscreen works reliably!
  const commandHandlers = {};
  window.AstraMobileBridge = {
    register(name, fn) { commandHandlers[name] = fn; },
    dispatch(action, arg) {
      const fn = commandHandlers[action];
      if (typeof fn === 'function') {
        try { fn(arg); } catch (e) { console.warn('AstraMobileBridge error:', action, e); }
      }
    }
  };

  try {
    const titleDesc = Object.getOwnPropertyDescriptor(Document.prototype, 'title') ||
      Object.getOwnPropertyDescriptor(HTMLDocument.prototype, 'title');
    if (titleDesc && titleDesc.configurable && titleDesc.set && titleDesc.get) {
      Object.defineProperty(document, 'title', {
        configurable: true,
        enumerable: true,
        get() { return titleDesc.get.call(this); },
        set(value) {
          const text = String(value == null ? '' : value);
          if (text.startsWith('ASTRA_MOBILE_CMD:')) {
            const rest = text.slice('ASTRA_MOBILE_CMD:'.length);
            const sep = rest.indexOf(':');
            const action = sep >= 0 ? rest.slice(0, sep) : rest;
            const arg = sep >= 0 ? rest.slice(sep + 1) : '';
            window.AstraMobileBridge.dispatch(action, arg);
            return;
          }
          titleDesc.set.call(this, text);
        }
      });
    }
  } catch (_) {}

  document.addEventListener('DOMContentLoaded', () => {
    const display = document.getElementById('astra-mobile-display');
    const canvas = document.getElementById('canvas');
    const orientationButton = document.getElementById('astra-mobile-orientation');
    const orientationHint = document.getElementById('astra-mobile-hint');
    const rotateButton = document.getElementById('astra-mobile-rotate-btn');
    const portrait = matchMedia('(orientation: portrait)');
    const login = document.getElementById('astra-mobile-login');
    const account = document.getElementById('astra-mobile-account');
    const password = document.getElementById('astra-mobile-password');
    const remember = document.getElementById('astra-mobile-remember');
    const reveal = document.getElementById('astra-mobile-show-password');
    const submit = document.getElementById('astra-mobile-submit');
    const loginState = document.getElementById('astra-mobile-login-state');
    const webOptionsPanel = document.getElementById('astra-web-options-panel');
    const webOptionsButton = document.getElementById('astra-web-options-button');
    const webOptionsClose = document.getElementById('astra-web-options-close');
    const viewport = window.visualViewport;
    const devTools = window.AstraDevTools.enabled();
    document.getElementById('astra-web-options').hidden = !devTools;
    if (devTools) root.dataset.astraDevTools = '';

    const layoutLogin = () => {
      if (viewport) login.style.setProperty('--login-viewport-height', `${Math.round(viewport.height)}px`);
    };
    viewport?.addEventListener('resize', layoutLogin);
    layoutLogin();

    const downloadCatalog = () => Module.astraPrepareSpritesPromise;

    Module.astraMobileLogin = (visible, savedAccount, shouldRemember) => {
      // The client opens the form early and confirms it later: keep what the
      // player already typed when it is shown again.
      if (visible && !login.hidden) {
        if (!account.value) account.value = savedAccount;
        return;
      }
      login.hidden = !visible;
      password.value = '';
      password.type = 'password';
      reveal.textContent = 'Ver';
      reveal.setAttribute('aria-label', 'Mostrar senha');
      reveal.setAttribute('aria-pressed', 'false');
      submit.disabled = false;
      loginState.textContent = '';
      if (visible) {
        account.value = savedAccount;
        remember.checked = shouldRemember;
      }
    };

    reveal.addEventListener('click', () => {
      const visible = password.type === 'password';
      password.type = visible ? 'text' : 'password';
      reveal.textContent = visible ? 'Ocultar' : 'Ver';
      reveal.setAttribute('aria-label', visible ? 'Ocultar senha' : 'Mostrar senha');
      reveal.setAttribute('aria-pressed', String(visible));
    });

    login.querySelector('form').addEventListener('submit', async event => {
      event.preventDefault();
      if (submit.disabled || !account.value.trim() || !password.value) return;
      submit.disabled = true;
      loginState.textContent = 'Preparando dados do jogo…';
      try {
        await downloadCatalog();
        if (login.hidden || !account.value.trim() || !password.value) return;
        Module.ccall('astra_browser_mobile_login', null, ['string', 'string', 'number'],
          [account.value.trim(), password.value, Number(remember.checked)]);
        // astraMobileLogin(false) clears the password once the client accepts the attempt.
        document.activeElement?.blur();
      } catch {
        loginState.textContent = 'Não foi possível carregar os dados. Recarregue a página para tentar novamente.';
      } finally {
        submit.disabled = false;
      }
    });

    window.addEventListener('pagehide', () => { password.value = ''; });
    document.getElementById('astra-open-keyboard')?.addEventListener('pointerdown', event => event.preventDefault());

    const canFullscreen = () => document.fullscreenEnabled && typeof root.requestFullscreen === 'function';
    let fullscreenFailed = false;
    const syncDisplay = () => {
      const fullscreen = Boolean(document.fullscreenElement);
      orientationButton.hidden = !fullscreen && !canFullscreen();
      // Upright handhelds keep fullscreen (the game stays in landscape), so the button
      // only offers what it does there.
      const canLeave = fullscreen && !(handheld && portrait.matches);
      orientationButton.textContent = canLeave ? 'Sair da tela cheia' : 'Tela cheia';
      orientationButton.setAttribute('aria-pressed', String(fullscreen));
      orientationHint.hidden = !portrait.matches && !fullscreenFailed;
      orientationHint.textContent = portrait.matches
        ? 'Ative a rotação automática e vire o celular.'
        : 'Seu navegador não conseguiu abrir a tela cheia.';
      display.hidden = orientationButton.hidden && orientationHint.hidden;
      // Without fullscreen (iPhone Safari) the rotate card only asks to turn the device.
      if (rotateButton) rotateButton.hidden = !canFullscreen();
    };

    // Chrome Android locks the orientation only in fullscreen.
    // One request at a time: the first-touch handler and a button can share a tap.
    let landscapeRequest = null;
    const enterLandscape = () => {
      if (landscapeRequest) return landscapeRequest;
      const request = (async () => {
        if (!document.fullscreenElement) {
          if (!canFullscreen()) return false;
          await root.requestFullscreen({ navigationUI: 'hide' });
        }
        try { await screen.orientation?.lock?.('landscape'); return true; }
        catch { return false; } // The rotate card still asks the player to turn the device.
      })();
      landscapeRequest = request;
      const clear = () => { if (landscapeRequest === request) landscapeRequest = null; };
      request.then(clear, clear);
      return request;
    };

    const toggleFullscreenLandscape = async () => {
      fullscreenFailed = false;
      try {
        if (document.fullscreenElement && !(handheld && portrait.matches)) {
          await document.exitFullscreen();
        } else {
          await enterLandscape();
        }
      } catch {
        fullscreenFailed = true;
      }
      syncDisplay();
    };

    // Ask once, on the first touch the browser accepts as a user gesture.
    // Leaving fullscreen later is the player's choice; the rotate card and the
    // in-game Tela Cheia entry bring it back.
    if (handheld) {
      const gestures = ['pointerup', 'touchend', 'click', 'keydown'];
      const firstGesture = event => {
        if (event.target?.closest?.('a[href]')) return; // "Abrir modo PC" navigates away.
        gestures.forEach(type => removeEventListener(type, firstGesture, true));
        if (document.fullscreenElement) return;
        enterLandscape().catch(() => { fullscreenFailed = true; }).finally(syncDisplay);
      };
      gestures.forEach(type => addEventListener(type, firstGesture, { capture: true, passive: true }));
    }

    orientationButton.addEventListener('click', toggleFullscreenLandscape);
    rotateButton?.addEventListener('click', toggleFullscreenLandscape);
    webOptionsClose?.addEventListener('click', () => {
      if (webOptionsPanel) webOptionsPanel.hidden = true;
      webOptionsButton?.setAttribute('aria-expanded', 'false');
    });

    // Register synchronous bridge handlers triggered from in-game Lua Menu / Settings
    window.AstraMobileBridge.register('fullscreen', () => {
      toggleFullscreenLandscape();
    });
    window.AstraMobileBridge.register('weboptions', () => {
      if (!devTools || !webOptionsPanel) return;
      webOptionsPanel.hidden = !webOptionsPanel.hidden;
      webOptionsButton?.setAttribute('aria-expanded', String(!webOptionsPanel.hidden));
    });
    window.AstraMobileBridge.register('joystick', (side) => {
      const normalized = side === 'right' ? 'right' : 'left';
      root.dataset.joystickSide = normalized;
      try { localStorage.setItem('astra-mobile-v4-joystick-side', normalized); } catch (_) {}
      window.AstraMobileJoystick?.release?.();
    });
    window.AstraMobileBridge.register('desktop', () => {
      location.assign(new URL('../astraclient.html?mode=desktop', location.href));
    });
    // Proportional WebGL modal viewport scaler:
    // Keeps gameplay HUD at comfortable thumb scale, and when any large desktop modal opens
    // (Task Hunt, Imbuements, Cyclopedia, Store, Wheel, Market, Highscores, Options, etc.)
    // scales ONLY the canvas virtual backing resolution proportionally so the modal fits
    // 100% centered at its exact native internal layout with ZERO squishing or overlap,
    // while mapping mouse/touch coordinates 1-to-1 with sub-pixel accuracy!
    const origGetCanvasRect = canvas ? canvas.getBoundingClientRect.bind(canvas) : null;
    let modalCanvasScale = 1.0;
    let baseDensity = 0;
    let lastModalNeed = null;

    const applyModalViewportFit = () => {
      if (!canvas || !origGetCanvasRect) return;
      const r = origGetCanvasRect();
      const rw = r.width || window.innerWidth || 844;
      const rh = r.height || window.innerHeight || 390;
      if (modalCanvasScale <= 1.001 && canvas.width > 0 && rw > 0) {
        baseDensity = canvas.width / rw;
      }
      const density = baseDensity > 0 ? baseDensity : Math.max(1.0, window.devicePixelRatio || 1.25);
      const curW = Math.round(rw * density);
      const curH = Math.round(rh * density);
      let nextScale = 1.0;
      if (lastModalNeed && lastModalNeed.w > 0 && lastModalNeed.h > 0 && curW > 0 && curH > 0) {
        const k = Math.max(1.0, lastModalNeed.w / curW, lastModalNeed.h / curH);
        if (k > 1.01) {
          nextScale = Math.min(2.8, Math.ceil(k * 50) / 50);
        }
      }
      if (Math.abs(nextScale - modalCanvasScale) > 0.005) {
        modalCanvasScale = nextScale;
        Module.astraModalViewportScale = nextScale;
        window.dispatchEvent(new Event('resize'));
      }
    };

    window.AstraMobileBridge.register('modal', (payload) => {
      const text = String(payload || '');
      const isOpen = (text === '1' || text === 'true' || text.startsWith('1:'));
      if (isOpen) {
        root.setAttribute('data-astra-modal-open', '');
        window.AstraMobileJoystick?.release?.();
        const dims = text.startsWith('1:') ? text.slice(2).split('x') : null;
        const needW = dims && dims.length === 2 ? parseInt(dims[0], 10) : 0;
        const needH = dims && dims.length === 2 ? parseInt(dims[1], 10) : 0;
        lastModalNeed = (needW > 0 && needH > 0) ? { w: needW, h: needH } : null;
      } else {
        root.removeAttribute('data-astra-modal-open');
        lastModalNeed = null;
      }
      applyModalViewportFit();
      window.AstraMobileJoystick?.sync?.();
    });
    window.addEventListener('orientationchange', () => setTimeout(applyModalViewportFit, 150));

    portrait.addEventListener('change', syncDisplay);
    document.addEventListener('fullscreenchange', syncDisplay);
    syncDisplay();

    // Mobile browser chrome can resize the canvas without a window resize.
    // Feed the resulting CSS dimensions through the engine's normal handler.
    // A rotation or the browser bar sliding away resizes the canvas on many
    // consecutive frames; each resize makes the engine rebuild its framebuffers.
    // Wait until the size settles and skip sizes the engine already has.
    if (typeof ResizeObserver === 'function') {
      let settleTimer = 0, lastWidth = -1, lastHeight = -1;
      const flush = () => {
        settleTimer = 0;
        const rect = origGetCanvasRect();
        const width = Math.round(rect.width), height = Math.round(rect.height);
        if (width === lastWidth && height === lastHeight) return;
        lastWidth = width; lastHeight = height;
        applyModalViewportFit();
        window.dispatchEvent(new Event('resize'));
      };
      new ResizeObserver(() => {
        clearTimeout(settleTimer);
        settleTimer = setTimeout(flush, 90);
      }).observe(canvas);
    }
  }, { once: true });
})();

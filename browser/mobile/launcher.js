/* First screen only. Does not change game input, DPI, credentials or packets. */
(() => {
  'use strict';
  const el = id => document.getElementById(id);
  const api = AstraAssetCache;
  const isAndroid = /Android/i.test(navigator.userAgent);
  let manifest, store, current = 'checking', running = false, engineStarted = false;
  let finishStartup, cancelSplashFade, clientReady = false, startupFailed = false;
  let releasePreload, engineScript;
  const repairKey = `astra-full-verify:${location.pathname}`;
  let fullVerify = true; // Denied sessionStorage conservatively verifies each handoff.
  try { fullVerify = sessionStorage.getItem(repairKey) === 'on'; } catch (_) {}
  const closeStore = () => {
    if (store) { const previous = store; store = null; previous.close(); }
  };
  const clearEngineCallbacks = () => {
    if (engineScript) { engineScript.onload = engineScript.onerror = null; engineScript = null; }
  };
  const started = performance.now();
  const telemetry = { launcherMs: 0, downloadBytes: 0, cacheVerifiedBytes: 0, startupMs: null };
  let splashStage = 0;
  function setSplashStage(stage) {
    splashStage = Math.max(splashStage, stage);
    for (let index = 0; index < 4; index++)
      el(`splash-stage-${index}`).setAttribute('data-state', index < splashStage ? 'done' : index === splashStage ? 'active' : 'pending');
  }
  const loadingTips = [
    'Se a potion acabou, talvez seja hora de negociar com o monstro.',
    'O loot raro está chegando. O monstro ainda não recebeu o memorando.',
    'Pausa para respirar: até os heróis precisam de alguns segundos para carregar o mundo.'
  ];
  let tipTimer = null, lastTip = -1;
  function nextTip() {
    const offset = Math.floor(Math.random() * (loadingTips.length - 1));
    const index = lastTip < 0 ? offset : offset >= lastTip ? offset + 1 : offset;
    lastTip = index;
    el('splash-tip').textContent = loadingTips[index];
  }
  function stopTips() {
    if (tipTimer !== null) clearTimeout(tipTimer);
    tipTimer = null;
  }
  function startTips() {
    if (tipTimer !== null) return;
    el('splash-tip').textContent = 'O primeiro carregamento demora mais. Depois, os dados ficam salvos neste navegador para os próximos acessos.';
    const rotate = () => {
      if (tipTimer === null) return;
      nextTip();
      tipTimer = setTimeout(rotate, 8000);
    };
    tipTimer = setTimeout(rotate, 8000);
  }
  // Diagnostics are a development tool: a public page follows only the
  // deployment's trusted config.js and ignores the saved toggle.
  const devTools = window.AstraDevTools?.enabled() === true;
  let performanceEnabled = window.ASTRA_CONFIG.performance === true;
  const preferenceKey = `astra-performance:${location.pathname}`;
  if (devTools) try {
    const saved = localStorage.getItem(preferenceKey);
    if (saved === 'on' || saved === 'off') performanceEnabled = saved === 'on';
  } catch (_) {} // Private mode can deny localStorage, too.
  window.ASTRA_CONFIG.performance = performanceEnabled;
  el('launcher-performance-toggle').checked = performanceEnabled;
  const report = () => {
    el('astra-performance').hidden = !performanceEnabled;
    if (!performanceEnabled) return;
    el('astra-performance-values').textContent = JSON.stringify(telemetry, null, 2);
  };
  el('launcher-performance-toggle').addEventListener('change', event => {
    performanceEnabled = event.target.checked;
    window.ASTRA_CONFIG.performance = performanceEnabled;
    try { localStorage.setItem(preferenceKey, performanceEnabled ? 'on' : 'off'); } catch (_) {}
    report();
  });
  el('astra-web-options-button').addEventListener('click', () => {
    const panel = el('astra-web-options-panel');
    panel.hidden = !panel.hidden;
    el('astra-web-options-button').setAttribute('aria-expanded', String(!panel.hidden));
  });
  el('astra-performance-close').addEventListener('click', () => {
    el('launcher-performance-toggle').checked = false;
    el('launcher-performance-toggle').dispatchEvent(new Event('change'));
  });
  function explainError(value) {
    const detail = String(value && value.message || value || '').trim();
    const cases = [
      [/array\s*buffer allocation failed|out of memory|cannot allocate memory/i,
        'Memória RAM insuficiente para abrir os dados do jogo.',
        'Feche outros aplicativos e abas e tente novamente. Se continuar, este aparelho pode não ter RAM suficiente para o pacote Web; use o cliente instalado ou outro aparelho. Limpar armazenamento não aumenta a RAM.'],
      [/memory access out of bounds/i,
        'O mecanismo do jogo acessou uma área inválida da memória.',
        'Recarregue a página. Se acontecer novamente, envie o horário da falha ao suporte para análise do cliente Web.'],
      [/quota|storage.*(?:unavailable|blocked|failed)|indexeddb|armazenamento indisponível/i,
        'O navegador não conseguiu acessar ou salvar os dados do jogo.',
        'Saia do modo anônimo, permita o armazenamento deste site, feche outras abas do Astra Web e tente Recarregar / Reparar.'],
      [/manifest|engine\/package mismatch|unexpected length|integrity|incomplete|corrupt|invalid game data|data\.zip|working directory/i,
        'Os arquivos do jogo estão ausentes, incompletos ou incompatíveis.',
        'Use Recarregar / Reparar. Se persistir após usar Limpar dados do jogo, o administrador deve republicar o pacote completo.'],
      [/engine script is missing|unable to load the browser engine|failed to fetch.*(?:\.js|\.wasm)|webassembly.*(?:fetch|compile|instantiate)/i,
        'O mecanismo do Astra Web não carregou corretamente.',
        'Recarregue a página. Se continuar, o administrador deve conferir se os arquivos JS e WASM da mesma compilação foram publicados.'],
      [/coop|coep|cross-origin isolation|crossoriginisolated/i,
        'Falta a configuração de isolamento exigida pelo cliente Web.',
        'O administrador deve configurar os cabeçalhos COOP/COEP no servidor do site; recarregar ou limpar cache não resolve sozinho.'],
      [/webgl ?2|webgl context lost|gpu/i,
        'O navegador ou a GPU não disponibilizou WebGL 2.',
        'Atualize o navegador, ative a aceleração gráfica e tente novamente. Se o aparelho não oferecer WebGL 2, use o cliente instalado.'],
      [/https|mixed content|invalid astraclient endpoint|websocket|hostname|endpoint port/i,
        'A conexão segura com o servidor do jogo está configurada incorretamente.',
        'O administrador deve conferir HTTPS, endereço, porta e WSS do Astra Web.'],
      [/restore.*(?:settings|data)|idbfs/i,
        'As configurações salvas neste navegador não puderam ser restauradas.',
        'Tente Recarregar / Reparar. Se persistir, remova os dados deste site no navegador; isso apagará as preferências salvas localmente.'],
      [/download failed|failed to fetch|network|fetch/i,
        'Não foi possível baixar os dados do jogo.',
        'Confira a conexão com a internet e tente Recarregar / Reparar. Se persistir, avise o administrador para conferir os arquivos do site.']
    ];
    const match = cases.find(([pattern]) => pattern.test(detail));
    const title = match ? match[1] : 'Falha inesperada ao abrir o Astra Web.';
    const advice = match ? match[2] : 'Tente Recarregar / Reparar. Se persistir, envie o detalhe técnico ao suporte.';
    // Keep the friendly diagnosis, but never hide the engine message. It is
    // the only reliable way to distinguish a stale browser cache from a
    // genuinely incomplete deployment when support needs to investigate.
    return `Erro: ${title}\nOrientação: ${advice}${detail ? `\nDetalhe técnico: ${detail}` : ''}`;
  }
  function message(text, error = false) {
    const shown = error ? explainError(text) : text;
    if (error) console.error('Astra Web:', text);
    el('launcher-message').textContent = shown;
    el('launcher-message').classList.toggle('error', error);
    el('splash-message').textContent = shown;
  }
  function mode(value) {
    el('astra-launcher').setAttribute('data-mode', value);
    el('android-app-fallback').hidden = value !== 'error' || !isAndroid;
    el('astra-launcher').setAttribute('aria-busy', String(value === 'loading'));
    el('launcher-splash').hidden = value === 'manage';
    el('launcher-splash').setAttribute('aria-busy', String(value === 'loading'));
    el('splash-title').textContent = value === 'error' ? 'Não foi possível abrir o Astra Web' : 'Abrindo Astra Web';
    if (value === 'loading') {
      splashStage = 0;
      setSplashStage(0);
      el('splash-progress-row').hidden = false;
      el('splash-progress').removeAttribute('value');
      el('splash-progress').hidden = false;
      el('splash-percent').hidden = true;
      startTips();
    }
    else { stopTips(); el('splash-tip').textContent = ''; }
    if (value === 'error') { el('splash-progress').hidden = true; el('splash-percent').hidden = true; }
  }
  function dismissSplash() {
    const overlay = el('astra-launcher');
    const hide = () => { overlay.hidden = true; el('canvas').focus(); };
    if (window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches) {
      hide(); return;
    }
    let fallback;
    const complete = () => {
      if (!cancelSplashFade) return;
      cancelSplashFade();
      if (!startupFailed) hide();
    };
    const onEnd = event => {
      if (event.target === overlay && event.propertyName === 'opacity' && !event.pseudoElement) complete();
    };
    cancelSplashFade = () => {
      clearTimeout(fallback);
      overlay.removeEventListener('transitionend', onEnd);
      overlay.removeAttribute('data-fading');
      cancelSplashFade = null;
    };
    overlay.addEventListener('transitionend', onEnd);
    overlay.setAttribute('data-fading', '');
    // Visual cleanup only: startup has already reached its first rendered frame.
    fallback = setTimeout(complete, 500);
  }
  function update() {
    const labels = { checking: 'Verificando dados', missing: 'Primeiro acesso', installed: 'Pronto para jogar',
      outdated: 'Atualização disponível', unavailable: 'Sem armazenamento local', error: 'Reparo necessário', starting: 'Abrindo jogo' };
    el('launcher-state').textContent = labels[current];
    if (manifest) el('launcher-size').textContent = `${(manifest.size / 1048576).toFixed(1)} MiB · ${current === 'installed' ? 'salvos neste navegador' : 'dados do jogo'}`;
    el('launcher-state').className = current === 'installed' ? 'ready' : current === 'error' ? 'error' : '';
    el('launcher-update').disabled = running || !store;
    el('launcher-uninstall').disabled = running || !store || current === 'missing';
    el('launcher-play').disabled = running || !manifest;
    el('launcher-card').setAttribute('aria-busy', String(running));
  }
  function progress(bytes, total, label) {
    const percent = total > 0 ? Math.min(100, Math.max(0, Math.floor(bytes * 100 / total))) : 0;
    for (const prefix of ['launcher', 'splash']) {
      el(`${prefix}-progress-row`).hidden = false;
      const bar = el(`${prefix}-progress`);
      bar.max = 100; bar.value = percent;
      el(`${prefix}-percent`).textContent = `${percent}%`;
    }
    el('splash-percent').hidden = false;
    message(label);
  }
  async function loadManifest() {
    const response = await fetch('asset-manifest.json', { cache: 'no-store', credentials: 'same-origin' });
    if (!response.ok) throw new Error('Game data manifest is missing. Rebuild the browser bundle.');
    manifest = api.validateManifest(await response.json());
    // The data archive and Emscripten loader are generated as one build. The
    // archive has integrity metadata, but the engine files used a fixed query
    // string and browsers could reuse an older loader for the whole server
    // cache lifetime. Tie their cache key to this package instead.
    window.ASTRA_ENGINE_VERSION = manifest.engineUuid || manifest.uuid;
    window.ASTRA_WASM_FILE = manifest.wasmFile;
    window.ASTRA_DATA_FILE = manifest.file;
    el('launcher-version').textContent = manifest.version;
  }
  const fetchData = range => range && range.packed
    ? fetch(range.packed, { credentials: 'same-origin' }) // Named by its hash.
    : fetch(manifest.file + '?v=' + manifest.uuid, { cache: 'no-cache', credentials: 'same-origin', headers: range ? {Range: 'bytes=' + range.start + '-' + range.end} : {} });
  function engineUrl() {
    const source = el('astra-engine').content.querySelector('script[src]');
    if (!source) throw new Error('Browser engine script is missing. Rebuild the bundle.');
    const url = new URL(source.src, location.href);
    url.searchParams.set('v', window.ASTRA_ENGINE_VERSION || 'development');
    return url.href;
  }
  // The engine used to start downloading only after the game data. Fetch and
  // compile it while the player is still on this page; a failure here changes
  // nothing, the engine loads by itself later and reports its own error.
  function prepareEngine() {
    if (!self.crossOriginIsolated || Module.instantiateWasm || typeof WebAssembly.compileStreaming !== 'function') return;
    const hint = document.createElement('link');
    hint.rel = 'preload'; hint.as = 'script'; hint.href = engineUrl();
    document.head.appendChild(hint);
    const wasmUrl = () => new URL(manifest.wasmFile, location.href).href;
    // A server that sends another MIME type makes compileStreaming fail: compile the bytes instead.
    const compile = address => WebAssembly.compileStreaming(fetch(address, { credentials: 'same-origin' }))
      .catch(() => fetch(address, { credentials: 'same-origin' }).then(response => {
        if (!response.ok) throw new Error('WebAssembly download failed: ' + response.status);
        return response.arrayBuffer();
      }).then(bytes => WebAssembly.compile(bytes)));
    const compileStarted = performance.now(), address = wasmUrl(), compiled = compile(address);
    compiled.then(() => { telemetry.engineCompiledMs = Math.round(performance.now() - compileStarted); report(); }, () => {});
    Module.instantiateWasm = (imports, done) => {
      // The manifest can be reloaded (data check); never start an engine from an older build.
      const current = wasmUrl();
      (current === address ? compiled.catch(() => compile(address)) : compile(current))
        .then(module => WebAssembly.instantiate(module, imports).then(instance => done(instance, module)))
        .catch(error => window.AstraLauncher.failed('WebAssembly instantiate failed: ' + (error.message || error)));
      return {};
    };
  }
  async function download() {
    if (!store) throw new Error('Armazenamento indisponível. Use Jogar para carregar os dados nesta sessão.');
    running = 'install'; update();
    await api.install(store, manifest, fetchData,
      (bytes, total, network = bytes) => { telemetry.downloadBytes = network; progress(bytes, total, 'Atualizando dados do jogo…'); });
    current = 'installed';
    message('Dados do jogo atualizados. Pronto para jogar.');
  }
  async function task(callback) {
    if (running || engineStarted) return;
    running = true; update(); el('launcher-confirm').hidden = true;
    try {
      // Serialize install/remove/Play across this deployment's launcher tabs.
      // Hold the Play lock until the SDK has consumed its preload package.
      if (navigator.locks && manifest) {
        const name = `astra-preload:${new URL('.', location.href).pathname}:astraclient.data`;
        await navigator.locks.request(name, { ifAvailable: true }, async lock => {
          if (lock) return callback();
          message('Aguardando outra aba terminar de preparar os dados do jogo…');
          return navigator.locks.request(name, callback);
        });
      }
      else await callback();
    }
    catch (error) {
      if (releasePreload) releasePreload();
      if (engineStarted) { window.AstraLauncher.failed(error.message || String(error)); return; }
      current = 'error'; message(error.message || String(error), true);
      mode('error'); el('launcher-reload').hidden = false;
    }
    finally { if (!engineStarted) { running = false; el('launcher-progress-row').hidden = true; update(); } report(); }
  }
  el('launcher-update').addEventListener('click', () => task(async () => {
    const previous = manifest.packageName;
    await loadManifest();
    if (manifest.packageName !== previous) {
      closeStore(); store = await api.openStore(window.indexedDB, location.pathname, manifest.packageName);
    }
    running = 'verify'; update();
    if (await api.verify(store, manifest,
      (bytes, total) => progress(bytes, total, 'Conferindo dados salvos neste navegador…'), true)) {
      current = 'installed';
      message('Os dados do jogo já estão atualizados.');
    } else await download();
  }));
  el('launcher-uninstall').addEventListener('click', () => {
    if (!running && !engineStarted) el('launcher-confirm').hidden = false;
  });
  el('launcher-cancel-remove').addEventListener('click', () => { el('launcher-confirm').hidden = true; });
  el('launcher-confirm-remove').addEventListener('click', () => task(async () => {
    await store.remove();
    if (Module.astraClearProgressiveCache) await Module.astraClearProgressiveCache();
    current = 'missing'; message('Dados do jogo limpos. Login e configurações foram mantidos.');
  }));
  el('launcher-play').addEventListener('click', () => {
    if (running || engineStarted) return;
    mode('loading'); message('Preparando dados do jogo…');
    telemetry.playClickedAtMs = Math.round(performance.now() - started);
    return task(async () => {
    message('Preparando dados do jogo…');
    if (!self.crossOriginIsolated) throw new Error('This site needs COOP/COEP headers. Start it with browser/serve.py.');
    if (!document.createElement('canvas').getContext('webgl2')) throw new Error('WebGL 2 is unavailable in this browser.');
    // The index inside the package and the sprite pages must come from one release.
    if (manifest.sprUuid && Module.astraPrepareSpritesPromise) {
      await Module.astraPrepareSpritesPromise;
      if (Module.astraSpriteUuid !== manifest.sprUuid)
        throw new Error('O jogo foi atualizado. Recarregue a página para continuar.');
    }
    const readStarted = performance.now();
    let data = null;
    if (store) {
      running = 'verify'; update();
      try { data = await api.readPackage(store, manifest, (bytes, total) => {
        telemetry.cacheReadBytes = bytes;
        if (telemetry.cacheIntegrityMode === 'full-verify') telemetry.cacheVerifiedBytes = bytes;
        progress(bytes, total, 'Conferindo dados salvos neste navegador…');
        // Without Web Locks another tab may be replacing chunks: check every byte.
      }, { fullVerify: fullVerify || !navigator.locks, diagnostics: performanceEnabled ? telemetry : null }); } catch (_) { closeStore(); }
    }
    telemetry.cacheReadMs = Math.round(performance.now() - readStarted);
    telemetry.cacheHit = !!data;
    if (!data) {
      running = 'install'; update();
      telemetry.cacheIntegrityMode = 'download';
      const downloadStarted = performance.now();
      data = await api.fetchPackage(store, manifest,
        fetchData,
        (bytes, total, network = bytes) => {
          telemetry.downloadBytes = network;
          progress(bytes, total, 'Carregando dados do jogo no navegador…');
        },
        () => { telemetry.persistentCacheUnavailable = true; });
      telemetry.downloadMs = Math.round(performance.now() - downloadStarted);
    }
    // Clear the request only after hashing the cached package or a fresh download.
    try { sessionStorage.removeItem(repairKey); } catch (_) {}
    fullVerify = false;
    telemetry.preloadedPackageMiB = data.byteLength / 1048576;
    setSplashStage(1);
    Module.getPreloadedPackage = (url, size) => {
      const expected = new URL(manifest.file, location.href).href;
      if (!data || new URL(url, location.href).href !== expected || size !== data.byteLength)
        throw new Error('Browser engine/package mismatch. Refresh the deployment.');
      const result = data;
      data = null; // FS owns views into this buffer after the SDK consumes it.
      return result;
    };
    releasePreload = () => { data = null; Module.getPreloadedPackage = null; releasePreload = null; };
    // Keep the canvas full-size underneath the launcher. Hiding/resizing it
    // during initialization would regress the known-good DPI and mouse path.
    running = true; current = 'starting'; update();
    el('launcher-progress-row').hidden = true;
    el('splash-progress').removeAttribute('value');
    el('splash-percent').hidden = true;
    const persistent = store && !telemetry.persistentCacheUnavailable;
    message(persistent ? 'Dados prontos. Abrindo Astra Web…' : 'Abrindo sem armazenamento permanente; os dados serão carregados novamente no próximo acesso.');
    if (!persistent) {
      el('astra-storage-status').textContent = 'Os dados do jogo não puderam ser salvos neste navegador. Permita o armazenamento do site e evite o modo anônimo.';
      if (devTools) {
        el('astra-web-options-panel').hidden = false;
        el('astra-web-options-button').setAttribute('aria-expanded', 'true');
      }
    }
    const source = engineUrl(), script = document.createElement('script');
    engineScript = script;
    script.src = source;
    script.onload = () => {
      clearEngineCallbacks();
      if (!startupFailed) setSplashStage(2);
      if (!startupFailed) window.AstraLauncher.phase('engineScriptFetchLoad', performance.now() - engineStart);
    };
    script.onerror = () => window.AstraLauncher.failed('Unable to load the browser engine. Refresh to retry.');
    engineStarted = true;
    telemetry.engineStartAtMs = Math.round(performance.now() - started);
    const engineStart = performance.now();
    telemetry.engineClockMs = engineStart;
    const ready = new Promise(resolve => { finishStartup = resolve; });
    document.body.appendChild(script);
    await ready;
    });
  });
  window.AstraLauncher = {
    status(text) { if (engineStarted && !clientReady && !startupFailed && text) message(text); },
    phase(name, milliseconds) {
      if (!performanceEnabled) return;
      if (!telemetry.stages) telemetry.stages = {};
      telemetry.stages[name] = Math.round(milliseconds * 100) / 100;
      report();
    },
    failed(text) {
      if (startupFailed) return;
      startupFailed = true; mode('error');
      if (cancelSplashFade) cancelSplashFade();
      current = 'error'; message(text, true);
      if (releasePreload) releasePreload();
      clearEngineCallbacks();
      closeStore();
      update();
      // A partially initialized engine must not be instantiated twice.
      el('launcher-reload').hidden = false;
      el('astra-launcher').hidden = false;
      if (finishStartup) { finishStartup(); finishStartup = null; }
    },
    ready() {
      if (clientReady || startupFailed) return;
      clientReady = true;
      setSplashStage(4);
      stopTips();
      telemetry.startupMs = Math.round(performance.now() - telemetry.engineClockMs);
      telemetry.clientInitMs = telemetry.startupMs - telemetry.wasmReadyMs;
      telemetry.firstFrameMs = Math.round(performance.now() - started);
      telemetry.playToFirstFrameMs = telemetry.firstFrameMs - telemetry.playClickedAtMs;
      delete telemetry.engineClockMs;
      if (releasePreload) releasePreload();
      clearEngineCallbacks();
      dismissSplash();
      closeStore();
      if (finishStartup) { finishStartup(); finishStartup = null; }
      report();
    },
    runtimeInitialized() {
      if (startupFailed || clientReady) return;
      setSplashStage(3);
      telemetry.wasmReadyMs = Math.round(performance.now() - telemetry.engineClockMs);
      message('Carregando recursos do jogo…');
      report();
    },
    frameStats(stats) { telemetry.render = stats; report(); }
  };
  el('launcher-reload').addEventListener('click', () => {
    try { sessionStorage.setItem(repairKey, 'on'); } catch (_) {}
    window.location.reload();
  });
  window.addEventListener('pagehide', () => {
    stopTips();
    closeStore();
    if (cancelSplashFade) cancelSplashFade();
    if (clientReady && !startupFailed) el('astra-launcher').hidden = true;
  });
  window.addEventListener('pageshow', event => {
    // bfcache restores this JS state, but pagehide already closed its cache handle.
    // Start a fresh launcher instead of reusing closed storage or a suspended engine.
    if (event.persisted) window.location.reload();
  });
  (async () => {
    try {
      await loadManifest();
      prepareEngine();
      try {
        store = await api.openStore(window.indexedDB, location.pathname, manifest.packageName);
        current = await api.state(store, manifest);
        message(current === 'installed' ? 'Dados prontos. Clique em Jogar agora.' : 'No primeiro acesso, Jogar agora carregará os dados do jogo neste navegador.');
      } catch (_) {
        current = 'unavailable';
        message('Armazenamento indisponível. Jogar agora ainda pode carregar os dados nesta sessão.');
      }
    } catch (error) {
      current = 'error'; message(error.message || String(error), true);
      mode('error'); el('launcher-reload').hidden = false;
    }
    telemetry.launcherMs = Math.round(performance.now() - started);
    update(); report();
  })();
})();

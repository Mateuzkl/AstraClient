const statusElement = document.getElementById('astra-status');
const setAstraStatus = (message) => {
  statusElement.textContent = message || '';
  if (window.AstraLauncher) AstraLauncher.status(message);
};
const credentialNotice = (message, error = false) => {
  document.getElementById('astra-credentials-status').textContent = message;
  // The panel that shows this notice exists for development only.
  if (error && window.AstraDevTools?.enabled()) {
    document.getElementById('astra-web-options-panel').hidden = false;
    document.getElementById('astra-web-options-button').setAttribute('aria-expanded', 'true');
  } else if (error) {
    console.warn('Astra Web:', message);
  }
};
let credentialStorage;
try { credentialStorage = window.indexedDB; } catch (_) {}
const credentialVault = AstraCredentials.create({ indexedDB: credentialStorage, crypto: window.crypto,
  location: window.location, secure: window.isSecureContext, notify: credentialNotice });
document.getElementById('astra-forget-login').addEventListener('click', () => credentialVault.forget());

// Keep the Emscripten JavaScript and WebAssembly from the same published build.
// tools/mobile_release.cjs writes the hash of the engine here.
window.ASTRA_ENGINE_VERSION = 'development';
// Read once: launcher.js later replaces ASTRA_ENGINE_VERSION with the package hash.
window.ASTRA_DEVELOPMENT_BUILD = window.ASTRA_ENGINE_VERSION === 'development';

const STARTUP_STAGES = {
  'Loading libraries...': 'Carregando bibliotecas…',
  'Loading modules...': 'Carregando módulos…',
  'Loading resources...': 'Carregando recursos…',
  'Initializing client...': 'Iniciando o cliente…',
  'Building interface...': 'Montando a interface…',
  'Loading game modules...': 'Carregando o jogo…',
  'Loading extensions...': 'Carregando extensões…',
};

var Module = {
  astraCredentials: credentialVault,
  canvas: document.getElementById('canvas'),
  arguments: ['-mobile-lite'],
  locateFile: (path) => {
    if (path === 'astraclient.wasm')
      return new URL(window.ASTRA_WASM_FILE, self.location.href).href;
    if (path === 'astraclient.data')
      return new URL(window.ASTRA_DATA_FILE || path, self.location.href).href;
    const url = new URL(path, self.location.href);
    if (path.endsWith('.wasm') || path.endsWith('.js'))
      url.searchParams.set('v', window.ASTRA_ENGINE_VERSION);
    return url.href;
  },
  print: (...values) => console.log(...values),
  printErr: (...values) => console.error(...values),
  setStatus: setAstraStatus,
  onAbort: (reason) => { setAstraStatus('O Astra Web foi interrompido.'); AstraLauncher.failed(String(reason)); },
  monitorRunDependencies: (left) => setAstraStatus(left ? `Carregando recursos (${left} restantes)…` : ''),

  astraResolveWebSocketUrl: AstraBrowser.resolveWebSocketUrl,
  astraResolveHttpUrl: AstraBrowser.resolveHttpUrl,
  astraResolveGenericWebSocketUrl: AstraBrowser.resolveGenericWebSocketUrl,
  astraShowError: (message) => { setAstraStatus('Não foi possível abrir o Astra Web.'); AstraLauncher.failed(message); },
  astraClientReady: () => { setAstraStatus(''); AstraLauncher.ready(); },
  astraFrameStats: (stats) => AstraLauncher.frameStats(stats),
  astraStartupStage: (stage) => AstraLauncher.status(STARTUP_STAGES[stage] || stage),
  astraStartupPhase: (name, milliseconds) => AstraLauncher.phase(name, milliseconds),

  preRun: [() => {
    const fail = (message) => {
      setAstraStatus(message);
      throw new Error(message);
    };
    AstraBrowser.assertSecurePage();
    if (!self.crossOriginIsolated)
      fail('Cross-origin isolation is required. Serve with COOP: same-origin and COEP: require-corp.');
    if (!document.createElement('canvas').getContext('webgl2'))
      fail('This browser or GPU does not provide WebGL 2.');

    if (!FS.analyzePath('/user').exists) FS.mkdir('/user');
    FS.mount(IDBFS, {}, '/user');
    addRunDependency('astra-idbfs');
    addRunDependency('astra-credentials');
    credentialVault.restore().finally(() => removeRunDependency('astra-credentials'));
    const restoreStarted = performance.now();
    AstraLauncher.status('Restaurando configurações salvas…');
    AstraBrowser.restorePersistence(FS, error => {
      if (error) {
        AstraLauncher.failed('Unable to securely restore browser settings. Clear this site\'s saved settings and retry.');
        return;
      }
      AstraLauncher.phase('idbfsRestore', performance.now() - restoreStarted);
      removeRunDependency('astra-idbfs');
    });
  }],

  onRuntimeInitialized: () => {
    AstraLauncher.runtimeInitialized();
    setAstraStatus('');
    Module.canvas.focus();
    const persistence = AstraBrowser.createPersistence(FS, () => window.location.reload());
    Module.astraSyncUserData = persistence.sync;
    Module.astraReload = persistence.reload;
    if (Module.astraStopPersistence) Module.astraStopPersistence();
    Module.astraStopPersistence = AstraBrowser.installPersistenceHooks(persistence.sync);
  }
};

const notifyContext = lost => {
  if (Module._astra_browser_context_lost) Module._astra_browser_context_lost(lost ? 1 : 0);
};
Module.canvas.addEventListener('webglcontextlost', (event) => {
  event.preventDefault();
  notifyContext(true);
  setAstraStatus('A conexão com a GPU foi perdida. Se a imagem não voltar, recarregue a página.');
});
Module.canvas.addEventListener('webglcontextrestored', () => {
  notifyContext(false);
  setAstraStatus('');
});
Module.canvas.addEventListener('contextmenu', event => event.preventDefault());

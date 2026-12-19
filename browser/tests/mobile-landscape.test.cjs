const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');

const root = path.resolve(__dirname, '../..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8').replace(/\r/g, '');

// Runs the top of profile-v4.js (everything before DOMContentLoaded) for one browser.
function profile(userAgent, platform = 'Linux armv8l', maxTouchPoints = 5) {
  const dataset = {};
  const context = {
    navigator: { userAgent, platform, maxTouchPoints },
    location: { search: '', href: 'https://example.test/mobile/mobile.html' },
    localStorage: { getItem: () => null },
    document: { documentElement: { dataset }, addEventListener() {} },
    Document: function () {}, HTMLDocument: function () {},
    URL, URLSearchParams, console
  };
  context.window = context;
  vm.runInNewContext(read('browser/mobile/profile-v4.js'), context);
  return { dataset, window: context };
}

test('phones and tablets get the landscape-only layout, a desktop window does not', () => {
  assert.equal('astraHandheld' in profile('Mozilla/5.0 (Linux; Android 14)').dataset, true);
  assert.equal('astraHandheld' in profile('Mozilla/5.0 (iPhone; CPU iPhone OS 18_0)').dataset, true);
  assert.equal('astraHandheld' in profile('Mozilla/5.0 (Macintosh)', 'MacIntel', 5).dataset, true);
  assert.equal('astraHandheld' in profile('Mozilla/5.0 (Windows NT 10.0)', 'Win32', 0).dataset, false);
});

test('web options are a development tool only', () => {
  const { window } = profile('Mozilla/5.0 (Linux; Android 14)');
  window.ASTRA_ENGINE_VERSION = 'development';
  assert.equal(window.AstraDevTools.enabled(), true);
  window.ASTRA_ENGINE_VERSION = '0123456789abcdef0123'; // stamped by tools/mobile_release.cjs
  assert.equal(window.AstraDevTools.enabled(), false);
  window.ASTRA_CONFIG = { devTools: true };
  assert.equal(window.AstraDevTools.enabled(), true);

  assert.match(read('browser/mobile/mobile.html'), /<div id="astra-web-options" hidden>/);
  assert.match(read('tools/mobile_release.cjs'), /ASTRA_ENGINE_VERSION = 'development'/);
  for (const file of ['modules/client_mobile/mobile.lua', 'modules/client_mobile/mobile.otui'])
    assert.doesNotMatch(read(file), /menuWebOptions|cfgWebOptions/, file);
});

test('an upright phone keeps the game at its landscape size behind the rotate card', () => {
  const css = read('browser/mobile/profile-v4.css');
  const portrait = css.slice(css.indexOf('/* ---- Phones and tablets play in landscape only ---- */'));
  assert.match(portrait, /\[data-astra-handheld\] #astra-root \{[^}]*width: 100dvh;[^}]*height: 100vw;/);
  assert.match(portrait, /\[data-astra-handheld\] #astra-mobile-rotate \{[^}]*display: grid;/);
});

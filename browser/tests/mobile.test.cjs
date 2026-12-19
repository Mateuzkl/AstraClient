const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const { release } = require('../../tools/mobile_release.cjs');
const { buildSprManifest } = require('../../tools/browser_bundle.cjs');

const root = path.resolve(__dirname, '../..');
const sha = bytes => crypto.createHash('sha256').update(bytes).digest('hex');

test('every script and dependency of a packaged module is packaged too', () => {
  const { files } = JSON.parse(fs.readFileSync(path.join(root, 'browser/production-assets.json'), 'utf8'));
  const listed = new Set(files), missing = [];
  for (const file of files.filter(name => name.endsWith('.otmod'))) {
    const source = fs.readFileSync(path.join(root, file), 'utf8').replace(/\r/g, '');
    const scripts = source.match(/^ +scripts: *\[([^\]]*)\]/m);
    for (const script of scripts ? scripts[1].split(',').map(value => value.trim()).filter(Boolean) : []) {
      const address = path.posix.join(path.posix.dirname(file), script.endsWith('.lua') ? script : script + '.lua');
      if (fs.existsSync(path.join(root, address)) && !listed.has(address)) missing.push(address);
    }
  }
  assert.deepEqual(missing, []);
});

test('mobile release names files by content and rejects a package that differs from its manifest', t => {
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'astra-mobile-'));
  t.after(() => fs.rmSync(work, { recursive: true, force: true }));
  const dist = path.join(work, 'dist'); fs.mkdirSync(path.join(dist, 'assets'), { recursive: true });
  const data = crypto.randomBytes(5 * 1024 * 1024), sprites = Buffer.alloc(16, 1), art = Buffer.from('art');
  sprites.writeUInt32LE(1, 4); // signature, one sprite, its address and its bytes
  const write = (name, value) => fs.writeFileSync(path.join(dist, name), value);
  write('astraclient.data', data); write('astraclient.js', 'engine'); write('astraclient.wasm', 'wasm');
  write('Tibia.spr', sprites); write('assets/' + sha(art) + '.png', art);
  write('asset-manifest.json', JSON.stringify({ file: 'astraclient.data', packageName: 'astraclient.data', uuid: 'sha256-' + sha(data) }));
  write('spr-manifest.json', JSON.stringify(buildSprManifest(path.join(dist, 'Tibia.spr'))));
  write('deferred-manifest.json', JSON.stringify({ files: [{ file: 'assets/' + sha(art) + '.png', size: art.length, sha256: 'sha256-' + sha(art) }] }));

  const out = path.join(work, 'out'); release(dist, out, '1.2.3');
  const manifest = JSON.parse(fs.readFileSync(path.join(out, 'asset-manifest.json'), 'utf8'));
  assert.equal(manifest.file, `astraclient-${sha(data).slice(0, 16)}.data`);
  assert.deepEqual(manifest.chunks.map(chunk => chunk.size), [4 * 1024 * 1024, 1024 * 1024]);
  assert.equal(manifest.chunks[1].sha256, sha(data.subarray(4 * 1024 * 1024)));
  assert.ok(fs.existsSync(path.join(out, manifest.wasmFile)));
  const bootstrap = fs.readFileSync(path.join(out, 'bootstrap.js'), 'utf8');
  assert.ok(bootstrap.includes(`ASTRA_ENGINE_VERSION = '${sha('engine').slice(0, 20)}'`));
  assert.match(fs.readFileSync(path.join(out, 'mobile.html'), 'utf8'),
    new RegExp('bootstrap\\.js\\?v=' + sha(bootstrap).slice(0, 20)));
  assert.throws(() => release(dist, out, '1.2.4'), /vazia/);
  write('Tibia.spr', Buffer.concat([sprites.subarray(0, 15), Buffer.from('x')]));
  assert.throws(() => release(dist, path.join(work, 'sprites'), '1.2.4'), /divergente/);
  write('Tibia.spr', sprites); write('assets/' + sha(art) + '.png', 'new');
  assert.throws(() => release(dist, path.join(work, 'art'), '1.2.4'), /divergente/);
  write('assets/' + sha(art) + '.png', art);
  write('astraclient.data', Buffer.concat([data, Buffer.from('x')]));
  assert.throws(() => release(dist, path.join(work, 'other'), '1.2.4'), /divergente/);
});

test('the PC page sends phones to the mobile client and keeps the explicit choice', () => {
  const source = fs.readFileSync(path.join(root, 'browser/mobile/device-redirect.js'), 'utf8');
  const visit = (userAgent, search = '', platform = 'Linux', maxTouchPoints = 5) => {
    let target = null;
    vm.runInNewContext(source, { URL, URLSearchParams, navigator: { userAgent, platform, maxTouchPoints },
      document: { currentScript: { src: 'https://example.test/mobile/device-redirect.js?v=1' } },
      location: { search, replace: value => { target = String(value); } } });
    return target;
  };
  const mobile = 'https://example.test/mobile/mobile.html';
  assert.equal(visit('Mozilla/5.0 (Linux; Android 14)'), mobile);
  assert.equal(visit('Mozilla/5.0 (Macintosh)', '', 'MacIntel', 5), mobile);
  assert.equal(visit('Mozilla/5.0 (Linux; Android 14)', '?mode=desktop'), null);
  assert.equal(visit('Mozilla/5.0 (Windows NT 10.0)', '', 'Win32', 10), null);
  assert.equal(visit('Mozilla/5.0 (Windows NT 10.0)', '?mode=mobile', 'Win32', 0), mobile);
});

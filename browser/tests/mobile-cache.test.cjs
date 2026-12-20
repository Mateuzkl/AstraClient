const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const zlib = require('node:zlib');
const { test } = require('node:test');
const api = require('../mobile/asset-cache.js');

const CHUNK = 4 * 1024 * 1024;
const sha = bytes => crypto.createHash('sha256').update(bytes).digest('hex');
const data = Buffer.alloc(5 * CHUNK + 1234);
for (let i = 0; i < data.length; i += 97) data[i] = i % 251;

function setup({ packed = true } = {}) {
  const chunks = [], files = new Map();
  for (let at = 0; at < data.length; at += CHUNK) {
    const slice = data.subarray(at, at + CHUNK), chunk = { size: slice.length, sha256: sha(slice) };
    if (packed) {
      const gz = zlib.gzipSync(slice);
      Object.assign(chunk, { packed: 'data/' + chunk.sha256 + '.gz', packedSize: gz.length });
      files.set(chunk.packed, gz);
    }
    chunks.push(chunk);
  }
  const manifest = api.validateManifest({ schema: 1, version: '8.60', packageName: 'dist/astraclient.data',
    file: 'astraclient-1.data', uuid: 'sha256-' + sha(data), size: data.length, chunkSize: CHUNK, chunks });
  const saved = new Map(); let meta = null;
  const store = { getMeta: async () => meta, putMeta: async value => { meta = value; },
    getChunk: async i => saved.get(i), putChunk: async (i, value) => { saved.set(i, value); },
    remove: async () => { saved.clear(); meta = null; } };
  const log = { packed: [], ranges: [], active: 0, peak: 0 };
  const fetchData = async range => {
    log.peak = Math.max(log.peak, ++log.active);
    await new Promise(resolve => setImmediate(resolve));
    log.active--;
    if (range.packed) {
      log.packed.push(range.packed);
      const body = files.get(range.packed);
      return body ? new Response(body) : new Response('', { status: 404 });
    }
    log.ranges.push(range.start);
    return new Response(data.subarray(range.start, range.end + 1), { status: 206,
      headers: { 'content-range': `bytes ${range.start}-${range.end}/${data.length}` } });
  };
  return { manifest, files, store, saved, log, fetchData, meta: () => meta };
}
const same = result => assert.equal(sha(Buffer.from(result)), sha(data));

test('packed chunks arrive in parallel, verified, and never use a Range', async () => {
  const { manifest, store, saved, log, fetchData } = setup();
  let last = 0, backwards = 0;
  same(await api.fetchPackage(store, manifest, fetchData, (bytes, total) => {
    if (bytes < last) backwards++;
    assert.ok(bytes <= total); last = bytes;
  }));
  assert.equal(log.ranges.length, 0);
  assert.equal(log.packed.length, manifest.chunks.length);
  assert.ok(log.peak > 1);
  assert.equal(backwards, 0);
  assert.equal(saved.size, manifest.chunks.length);
  assert.equal(await api.state(store, manifest), 'installed');
  same(await api.readPackage(store, manifest));
});

test('a damaged or missing packed file falls back to its Range', async () => {
  const { manifest, files, store, log, fetchData } = setup();
  files.set(manifest.chunks[1].packed, zlib.gzipSync(Buffer.alloc(CHUNK, 7)));
  files.delete(manifest.chunks[3].packed);
  files.set(manifest.chunks[4].packed, Buffer.from('not gzip'));
  same(await api.fetchPackage(store, manifest, fetchData));
  assert.deepEqual(log.ranges.sort((a, b) => a - b), [CHUNK, 3 * CHUNK, 4 * CHUNK]);
});

test('an update downloads only the chunks whose content changed', async () => {
  const { manifest, store, saved, log, fetchData } = setup();
  await api.fetchPackage(store, manifest, fetchData);
  saved.set(2, new ArrayBuffer(CHUNK)); log.packed.length = 0;
  same(await api.fetchPackage(store, manifest, fetchData));
  assert.deepEqual(log.packed, [manifest.chunks[2].packed]);
});

test('a server without Range is asked for the whole package only once', async () => {
  const { manifest, store } = setup({ packed: false });
  let requests = 0;
  same(await api.fetchPackage(store, manifest, async () => { requests++; return new Response(data); }));
  assert.equal(requests, 1);
  assert.equal(await api.state(store, manifest), 'installed');
});

test('bytes that match neither copy are rejected and never marked as installed', async () => {
  const { manifest, files, store, fetchData } = setup();
  files.delete(manifest.chunks[0].packed);
  await assert.rejects(api.fetchPackage(store, manifest, range => range.packed ? fetchData(range) :
    new Response(Buffer.alloc(CHUNK), { status: 206, headers: { 'content-range': `bytes 0-${CHUNK - 1}/${data.length}` } })), /integrity/);
  assert.notEqual(await api.state(store, manifest), 'installed');
});

test('the manifest cannot point a packed chunk at another file', () => {
  const { manifest } = setup();
  const chunks = manifest.chunks.map(chunk => ({ ...chunk }));
  chunks[0].packed = '../other.gz';
  assert.throws(() => api.validateManifest({ ...manifest, chunks }), /chunk manifest/);
});

test('every artwork the mobile policy defers passes the browser validator', t => {
  const fs = require('node:fs'), os = require('node:os'), path = require('node:path');
  const { loadPolicy, writeDeferred } = require('../../tools/browser_bundle.cjs');
  const { validate } = require('../mobile/deferred-assets.js');
  const root = path.resolve(__dirname, '../..');
  const policy = loadPolicy(path.join(root, 'browser/mobile-assets.json'));
  policy.files = policy.files.filter(name => fs.existsSync(path.join(root, name)));
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'astra-deferred-'));
  t.after(() => fs.rmSync(work, { recursive: true, force: true }));
  const files = writeDeferred(root, policy, work);
  assert.ok(files.length > 0);
  assert.doesNotThrow(() => validate({ schema: 1, files }));
  // A name the browser refuses stays in the boot package instead.
  const refused = policy.files.filter(name => name.endsWith('.png') && /\s/.test(name));
  for (const name of refused) assert.ok(!files.some(file => file.path === '/' + name), name);
});

'use strict';
const assert = require('node:assert/strict');
const { test } = require('node:test');
globalThis.crypto ||= require('node:crypto').webcrypto;
const api = require('../spr-pager.js');

const PAGE_SIZE = api.DEFAULT_PAGE_SIZE; // 262144 bytes (must match C++ PagedSprPageSize)
const digest = async bytes => Buffer.from(await crypto.subtle.digest('SHA-256', bytes)).toString('hex');

async function buildFixture(totalSize = PAGE_SIZE * 2 + 1808) {
  const full = new Uint8Array(totalSize);
  for (let i = 0; i < totalSize; ++i) full[i] = (i * 37 + 11) & 0xff;
  const hashes = [];
  for (let offset = 0; offset < totalSize; offset += PAGE_SIZE) {
    hashes.push(await digest(full.subarray(offset, Math.min(offset + PAGE_SIZE, totalSize))));
  }
  const manifest = api.validateSprManifest({
    schema: 1,
    version: '8.60',
    file: 'Tibia.spr',
    size: totalSize,
    signature: 0x4C220594,
    spriteCount: 100,
    indexBytes: 408,
    pageSize: PAGE_SIZE,
    uuid: 'sha256-' + await digest(full),
    hashes
  });
  const memStore = {
    meta: null,
    pages: new Map(),
    closed: false,
    async getMeta() { return this.meta; },
    async putMeta(v) { this.meta = v; },
    async getPage(i) { return this.pages.get(i); },
    async putPage(i, buf) { this.pages.set(i, buf); },
    async clearPages() { this.meta = null; this.pages.clear(); },
    close() { this.closed = true; }
  };
  return { full, manifest, memStore };
}

test('spr-pager rejects non-256 KiB pageSize manifests to match C++ PagedSprPageSize', async () => {
  const { manifest } = await buildFixture(PAGE_SIZE);
  assert.throws(() => api.validateSprManifest({ ...manifest, pageSize: 4096 }), /Invalid on-demand sprite manifest/);
});

test('spr-pager fetches only requested 256 KiB Range pages, verifies SHA-256 and caches in IDB', async () => {
  const { full, manifest, memStore } = await buildFixture(PAGE_SIZE * 2 + 1808);
  const rangesRequested = [];
  const fetcher = async (url, init) => {
    assert.equal(url, 'http://localhost/mobile/Tibia.spr');
    const match = /^bytes=(\d+)-(\d+)$/.exec(init.headers.Range);
    assert.ok(match);
    const start = Number(match[1]);
    const end = Number(match[2]);
    rangesRequested.push([start, end]);
    const slice = full.slice(start, end + 1);
    return new Response(slice, { status: 206 });
  };

  const delivered = [];
  let resolveDone;
  const done = new Promise(r => { resolveDone = r; });
  const pager = api.createPager({
    manifest,
    baseUrl: 'http://localhost/mobile/spr-manifest.json',
    store: memStore,
    fetcher,
    onDeliver(pageIndex, bytes, ok) {
      delivered.push({ pageIndex, size: bytes ? bytes.byteLength : 0, ok, first: bytes ? bytes[0] : -1 });
      if (delivered.length === 2) resolveDone();
    }
  });

  assert.equal(pager.requestPage(2), true);
  assert.equal(pager.requestPage(2), false, 'duplicate in-flight page must be deduplicated');
  assert.equal(pager.requestPage(0), true);
  await done;

  assert.deepEqual(rangesRequested, [[PAGE_SIZE * 2, PAGE_SIZE * 2 + 1807], [0, PAGE_SIZE - 1]]);
  assert.equal(delivered.length, 2);
  assert.deepEqual(delivered.map(d => [d.pageIndex, d.size, d.ok]), [[2, 1808, true], [0, PAGE_SIZE, true]]);
  assert.equal(pager.getStats().networkFetches, 2);
  assert.equal(pager.getStats().bytesTransferred, 1808 + PAGE_SIZE);
  assert.equal(memStore.pages.has(1), false);
  assert.equal(memStore.pages.has(2), true);

  // Second request for page 2 verifies SHA-256 and hits IndexedDB with ZERO network transfer.
  const hit = await new Promise(resolve => {
    const pager2 = api.createPager({
      manifest,
      baseUrl: 'http://localhost/mobile/spr-manifest.json',
      store: memStore,
      fetcher: async () => { throw new Error('network should not be called on valid IDB hit'); },
      onDeliver(pageIndex, bytes, ok) { resolve({ pageIndex, bytes, ok, stats: pager2.getStats() }); }
    });
    pager2.requestPage(2);
  });
  assert.equal(hit.ok, true);
  assert.equal(hit.bytes.byteLength, 1808);
  assert.equal(hit.stats.idbHits, 1);
  assert.equal(hit.stats.networkFetches, 0);
  pager.dispose();
  assert.equal(memStore.closed, true);
});

test('spr-pager rejects tampered Range payloads, corrupted IDB pages, and non-206 responses', async () => {
  const { full, manifest, memStore } = await buildFixture(PAGE_SIZE * 2);
  for (const mode of ['corrupt', 'status200']) {
    const result = await new Promise(resolve => {
      const pager = api.createPager({
        manifest,
        baseUrl: 'http://localhost/mobile/spr-manifest.json',
        fetcher: async () => {
          const payload = full.slice(0, PAGE_SIZE);
          if (mode === 'corrupt') payload[0] ^= 0xff;
          return new Response(payload, { status: mode === 'status200' ? 200 : 206 });
        },
        onDeliver(pageIndex, bytes, ok) { resolve({ pageIndex, bytes, ok, errors: pager.getStats().errors }); }
      });
      pager.requestPage(0);
    });
    assert.equal(result.ok, false, mode);
    assert.equal(result.bytes, null, mode);
    assert.equal(result.errors, 1, mode);
  }

  // Same-size corrupted page in IDB must fail SHA-256 and recover via network fetch.
  memStore.meta = { uuid: manifest.uuid, pageSize: PAGE_SIZE, size: manifest.size, version: '8.60' };
  const badBuf = full.slice(0, PAGE_SIZE);
  badBuf[10] ^= 0xff;
  memStore.pages.set(0, badBuf.buffer);
  let recoveredNetwork = 0;
  const recovered = await new Promise(resolve => {
    const pager = api.createPager({
      manifest,
      baseUrl: 'http://localhost/mobile/spr-manifest.json',
      store: memStore,
      fetcher: async () => { recoveredNetwork++; return new Response(full.slice(0, PAGE_SIZE), { status: 206 }); },
      onDeliver(pageIndex, bytes, ok) { resolve({ pageIndex, bytes, ok, stats: pager.getStats() }); }
    });
    pager.requestPage(0);
  });
  assert.equal(recovered.ok, true);
  assert.equal(recoveredNetwork, 1, 'corrupted IDB page must be re-fetched from network');
  assert.equal(recovered.stats.idbHits, 0);
});

test('spr-pager aborts stalled downloads on timeout and on dispose', async () => {
  const { manifest } = await buildFixture(PAGE_SIZE);
  let aborted = 0;
  let pager;
  const timedOut = await new Promise(resolve => {
    pager = api.createPager({
      manifest,
      baseUrl: 'http://localhost/mobile/spr-manifest.json',
      timeoutMs: 30,
      fetcher: (_url, init) => new Promise((_res, rej) => {
        if (init && init.signal) {
          init.signal.addEventListener('abort', () => { aborted++; rej(new Error('aborted')); });
        }
      }),
      onDeliver(pageIndex, bytes, ok) { resolve({ pageIndex, bytes, ok }); }
    });
    pager.requestPage(0);
  });
  await new Promise(r => setImmediate(r));
  assert.equal(timedOut.ok, false);
  assert.equal(aborted, 1);
  assert.equal(pager.getStats().errors, 1);
  assert.equal(pager.getStats().inFlight, 0);

  // Disposing immediately after requestPage (while store setup is pending) must never start a network fetch.
  let disposedFetches = 0;
  const slowStore = {
    getMeta: () => new Promise(r => setTimeout(() => r(null), 15)),
    putMeta: async () => {},
    getPage: async () => null,
    putPage: async () => {},
    clearPages: async () => {}
  };
  const pager2 = api.createPager({
    manifest,
    baseUrl: 'http://localhost/mobile/spr-manifest.json',
    store: slowStore,
    fetcher: async () => { disposedFetches++; return new Response(new Uint8Array(PAGE_SIZE), { status: 206 }); },
    onDeliver() {}
  });
  pager2.requestPage(0);
  pager2.dispose();
  await new Promise(r => setTimeout(r, 40));
  assert.equal(disposedFetches, 0, 'disposed pager must not start fetch after async store lookup');
});

test('spr-pager inactivity timeout allows slow streamed valid pages to finish', async () => {
  const { full, manifest } = await buildFixture(PAGE_SIZE);
  const res = await new Promise(resolve => {
    const pager = api.createPager({
      manifest,
      baseUrl: 'http://localhost/mobile/spr-manifest.json',
      timeoutMs: 60,
      fetcher: async () => {
        const stream = new ReadableStream({
          async start(controller) {
            const half = PAGE_SIZE / 2;
            await new Promise(r => setTimeout(r, 25));
            controller.enqueue(full.slice(0, half));
            await new Promise(r => setTimeout(r, 25));
            controller.enqueue(full.slice(half, PAGE_SIZE));
            controller.close();
          }
        });
        return new Response(stream, { status: 206 });
      },
      onDeliver(pageIndex, bytes, ok) { resolve({ pageIndex, bytes, ok }); }
    });
    pager.requestPage(0);
  });
  assert.equal(res.ok, true);
  assert.equal(res.bytes.byteLength, PAGE_SIZE);
});

test('spr-pager invalidates old cached pages automatically when manifest UUID changes', async () => {
  const { full, manifest, memStore } = await buildFixture(PAGE_SIZE * 2);
  memStore.meta = { uuid: 'sha256-' + '0'.repeat(64), pageSize: PAGE_SIZE, size: PAGE_SIZE * 2, version: '8.60' };
  memStore.pages.set(0, new ArrayBuffer(PAGE_SIZE));
  let fetched = 0;
  const res = await new Promise(resolve => {
    const pager = api.createPager({
      manifest,
      baseUrl: 'http://localhost/mobile/spr-manifest.json',
      store: memStore,
      fetcher: async () => { fetched++; return new Response(full.slice(0, PAGE_SIZE), { status: 206 }); },
      onDeliver(pageIndex, bytes, ok) { resolve({ pageIndex, bytes, ok }); }
    });
    pager.requestPage(0);
  });
  assert.equal(res.ok, true);
  assert.equal(fetched, 1, 'stale UUID cache must be cleared before serving pages');
  assert.equal(memStore.meta.uuid, manifest.uuid);
});

test("spr-pager prefetches pages into the store only, behind the pages the game draws", async () => {
  const { full, manifest, memStore } = await buildFixture(PAGE_SIZE * 4);
  const order = [];
  const gates = new Map();
  const fetcher = async (url, init) => {
    const start = Number(/^bytes=(\d+)-/.exec(init.headers.Range)[1]);
    const page = start / PAGE_SIZE;
    order.push(page);
    await new Promise(resolve => gates.set(page, resolve));
    return new Response(full.slice(start, start + PAGE_SIZE), { status: 206 });
  };
  const delivered = [];
  const pager = api.createPager({ manifest, baseUrl: "http://localhost/mobile/", store: memStore, fetcher,
    maxConcurrent: 2, onDeliver: (i, bytes, ok) => delivered.push([i, ok]) });
  const tick = () => new Promise(r => setTimeout(r, 20));

  // A demand page fills a slot; one slot stays free for demand, so no prefetch starts yet.
  assert.equal(pager.requestPage(0), true);
  assert.equal(pager.prefetchPage(1), true);
  assert.equal(pager.prefetchPage(2), true);
  assert.equal(pager.prefetchPage(1), false, "a page is queued once");
  await tick();
  assert.deepEqual(order, [0]);
  gates.get(0)();
  await tick();
  assert.deepEqual(delivered, [[0, true]]);
  // With no demand waiting, one background fetch runs (maxConcurrent - 1).
  assert.deepEqual(order, [0, 1]);
  // Page 2 is still queued: asking for it moves it to the demand queue at once.
  assert.equal(pager.requestPage(2), true);
  await tick();
  assert.deepEqual(order, [0, 1, 2]);
  gates.get(2)();
  await tick();
  assert.deepEqual(delivered, [[0, true], [2, true]]);
  // Page 1 runs in the background: asked for meanwhile, it is delivered when it ends.
  assert.equal(pager.requestPage(1), true);
  gates.get(1)();
  await tick();
  assert.deepEqual(delivered, [[0, true], [2, true], [1, true]]);
  assert.ok(memStore.pages.has(1) && memStore.pages.has(2));

  // A background page nobody asks for goes to the store and is not delivered.
  assert.equal(pager.prefetchPage(3), true);
  await tick();
  gates.get(3)();
  await tick();
  assert.equal(delivered.length, 3);
  assert.ok(memStore.pages.has(3));
  assert.equal(pager.getStats().prefetched, 2);
  pager.dispose();
});

test("spr-pager does not prefetch without a persistent store", async () => {
  const { manifest } = await buildFixture(PAGE_SIZE);
  const pager = api.createPager({ manifest, baseUrl: "http://localhost/mobile/", store: null,
    fetcher: async () => { throw new Error("no fetch expected"); } });
  assert.equal(pager.prefetchPage(0), false);
  pager.dispose();
});

test("spr-pager waits for the write of a prefetched page instead of downloading it again", async () => {
  const { full, manifest, memStore } = await buildFixture(PAGE_SIZE);
  let fetches = 0;
  const fetcher = async (url, init) => {
    fetches++;
    const start = Number(/^bytes=(\d+)-/.exec(init.headers.Range)[1]);
    return new Response(full.slice(start, start + PAGE_SIZE), { status: 206 });
  };
  let releaseWrite;
  const put = memStore.putPage.bind(memStore);
  memStore.putPage = (i, buf) => new Promise(resolve => { releaseWrite = () => { put(i, buf).then(resolve); }; });
  const delivered = [];
  const pager = api.createPager({ manifest, baseUrl: "http://localhost/mobile/", store: memStore, fetcher,
    maxConcurrent: 2, onDeliver: (i, bytes, ok) => delivered.push([i, ok]) });
  const tick = () => new Promise(r => setTimeout(r, 20));
  assert.equal(pager.prefetchPage(0), true);
  await tick();
  assert.equal(fetches, 1);
  assert.ok(releaseWrite, "the write is still in progress");
  // Asked for while its write is pending: it waits for the write, then reads the store.
  assert.equal(pager.requestPage(0), true);
  await tick();
  assert.deepEqual(delivered, []);
  releaseWrite();
  await tick();
  assert.deepEqual(delivered, [[0, true]]);
  assert.equal(fetches, 1, "no second download");
  assert.equal(pager.getStats().idbHits, 1);
  pager.dispose();
});

test("spr-pager does not prefetch with a single slot", async () => {
  const { full, manifest, memStore } = await buildFixture(PAGE_SIZE);
  let fetches = 0;
  const fetcher = async (url, init) => {
    fetches++;
    return new Response(full.slice(0, PAGE_SIZE), { status: 206 });
  };
  const pager = api.createPager({ manifest, baseUrl: "http://localhost/mobile/", store: memStore, fetcher, maxConcurrent: 1 });
  assert.equal(pager.prefetchPage(0), true);
  await new Promise(r => setTimeout(r, 30));
  assert.equal(fetches, 0, "the only slot stays free for drawn pages");
  pager.dispose();
});

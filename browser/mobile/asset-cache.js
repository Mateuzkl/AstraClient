/* Same-origin launcher adapter for Emscripten 6.0.8's existing preload cache. */
(function(root, factory) {
  const api = factory();
  if (typeof module === 'object' && module.exports) module.exports = api;
  else root.AstraAssetCache = api;
})(globalThis, () => {
  'use strict';
  const CHUNK_SIZE = 64 * 1024 * 1024;
  const hex = buffer => Array.from(new Uint8Array(buffer), n => n.toString(16).padStart(2, '0')).join('');
  const hash = async buffer => hex(await crypto.subtle.digest('SHA-256', buffer));
  const identity = m => JSON.stringify([m.schema, m.version, m.packageName, m.uuid, m.size, m.chunks]);
  const verifiedMeta = m => ({ uuid: m.uuid, chunkCount: m.chunks.length, size: m.size,
    astraVerifiedSchema: 1, astraManifest: identity(m) });
  const matches = (meta, m) => meta && meta.uuid === m.uuid && meta.chunkCount === m.chunks.length &&
    (meta.size === undefined || meta.size === m.size);
  function validateManifest(m) {
    const chunkSize=m && (m.chunkSize || CHUNK_SIZE);
    if (!m || m.schema !== 1 || m.version !== '8.60' || !/^astraclient(-[a-z0-9-]+)?\.data$/.test(m.file) ||
        typeof m.packageName !== 'string' || !m.packageName.endsWith('/astraclient.data') ||
        !/^sha256-[a-f0-9]{64}$/.test(m.uuid) || !Number.isSafeInteger(m.size) || m.size <= 0 ||
        m.size > 2147483648 || ![CHUNK_SIZE,4*1024*1024].includes(chunkSize) || !Array.isArray(m.chunks) || m.chunks.length !== Math.ceil(m.size / chunkSize))
      throw new Error('Invalid game data manifest. Rebuild or refresh the deployment.');
    let total = 0;
    for (let i = 0; i < m.chunks.length; ++i) {
      const c = m.chunks[i];
      if (!c || !/^[a-f0-9]{64}$/.test(c.sha256) ||
          c.size !== Math.min(chunkSize, m.size - i * chunkSize) ||
          (c.packed !== undefined && (c.packed !== `data/${c.sha256}.gz` || !Number.isSafeInteger(c.packedSize) || c.packedSize <= 0)))
        throw new Error('Invalid game data chunk manifest.');
      total += c.size;
    }
    if (total !== m.size) throw new Error('Invalid game data length.');
    return m;
  }

  function openStore(indexedDB, pathname, packageName) {
    if (!indexedDB) return Promise.reject(new Error('Browser storage is unavailable.'));
    const name = encodeURIComponent(pathname.slice(0, pathname.lastIndexOf('/')) + '/') + packageName;
    return new Promise((resolve, reject) => {
      const request = indexedDB.open('EM_PRELOAD_CACHE', 1);
      let expired = false;
      const timer = setTimeout(() => { expired = true; reject(new Error('Browser storage is blocked. Close other launcher tabs and retry.')); }, 5000);
      request.onupgradeneeded = () => {
        const db = request.result;
        for (const store of ['METADATA', 'PACKAGES'])
          if (!db.objectStoreNames.contains(store)) db.createObjectStore(store);
      };
      request.onerror = () => { clearTimeout(timer); reject(request.error || new Error('Unable to open browser storage.')); };
      request.onsuccess = () => {
        clearTimeout(timer);
        const db = request.result;
        let closed = false;
        const close = () => { if (!closed) { closed = true; db.close(); } };
        if (expired) { close(); return; }
        if (!['METADATA', 'PACKAGES'].every(s => db.objectStoreNames.contains(s))) {
          close(); reject(new Error('Incompatible browser asset cache.')); return;
        }
        db.onversionchange = close;
        const transaction = (store, mode, operation) => new Promise((ok, fail) => {
          const tx = db.transaction(store, mode);
          const req = operation(tx.objectStore(store));
          tx.oncomplete = () => ok(req.result);
          tx.onabort = () => fail(tx.error || req.error || new Error('Browser storage write failed.'));
          tx.onerror = () => {}; // Abort is the single completion path.
        });
        resolve({
          getMeta: () => transaction('METADATA', 'readonly', s => s.get('metadata/' + name)),
          putMeta: value => transaction('METADATA', 'readwrite', s => s.put(value, 'metadata/' + name)),
          getChunk: i => transaction('PACKAGES', 'readonly', s => s.get(`package/${name}/${i}`)),
          putChunk: (i, value) => transaction('PACKAGES', 'readwrite', s => s.put(value, `package/${name}/${i}`)),
          async remove() {
            // Remove the metadata first: interrupted writes are never "installed".
            await transaction('METADATA', 'readwrite', s => s.delete('metadata/' + name));
            const prefix = `package/${name}/`;
            await new Promise((ok, fail) => {
              const tx = db.transaction('PACKAGES', 'readwrite');
              const req = tx.objectStore('PACKAGES').openCursor(IDBKeyRange.bound(prefix, prefix + '\uffff'));
              req.onsuccess = () => { const cursor = req.result; if (cursor) { cursor.delete(); cursor.continue(); } };
              tx.oncomplete = ok;
              tx.onabort = () => fail(tx.error || new Error('Unable to remove game data.'));
              tx.onerror = () => {};
            });
          },
          close
        });
      };
    });
  }

  // Legacy SDK installs still need a full hash check; our metadata is committed last.
  async function state(store, manifest) {
    const meta = await store.getMeta();
    return !meta ? 'missing' : matches(meta, manifest) ? 'installed' : 'outdated';
  }
  async function verify(store, manifest, progress = () => {}, keepDamaged = false) {
    if (await state(store, manifest) !== 'installed') return false;
    let bytes = 0;
    for (let i = 0; i < manifest.chunks.length; i++) {
      const chunk = await store.getChunk(i);
      if (!(chunk instanceof ArrayBuffer) || chunk.byteLength !== manifest.chunks[i].size ||
          await hash(chunk) !== manifest.chunks[i].sha256) {
        // An incremental install reuses the healthy chunks.
        if (!keepDamaged) await store.remove();
        return false;
      }
      bytes += chunk.byteLength;
      progress(bytes, manifest.size);
    }
    await store.putMeta(verifiedMeta(manifest));
    return true;
  }
  async function readPackage(store, manifest, progress = () => {}, options = {}) {
    const meta = await store.getMeta();
    if (!matches(meta, manifest)) return null;
    const trusted = !options.fullVerify && meta.size === manifest.size &&
      meta.astraVerifiedSchema === 1 && meta.astraManifest === identity(manifest);
    // Performance-first policy: matching installs trust their original verified
    // writes. Same-size later corruption requires Repair/fullVerify to detect.
    const stats = options.diagnostics;
    if (stats) {
      stats.cacheIntegrityMode = trusted ? 'trusted-installed' : 'full-verify';
      stats.assetCacheReadMs = stats.assetCacheHashMs = stats.assetCacheCopyMs = 0;
    }
    // One final buffer plus one IDB chunk, rather than the SDK's all-chunks
    // array + concatenated package after a separate verification pass.
    const data = new Uint8Array(manifest.size);
    let offset = 0;
    for (let i = 0; i < manifest.chunks.length; i++) {
      let begin = stats ? performance.now() : 0;
      const chunk = await store.getChunk(i);
      if (stats) stats.assetCacheReadMs += performance.now() - begin;
      if (!(chunk instanceof ArrayBuffer) || chunk.byteLength !== manifest.chunks[i].size) {
        await store.remove(); return null;
      }
      if (!trusted) {
        begin = stats ? performance.now() : 0;
        const valid = await hash(chunk) === manifest.chunks[i].sha256;
        if (stats) stats.assetCacheHashMs += performance.now() - begin;
        if (!valid) { await store.remove(); return null; }
      }
      begin = stats ? performance.now() : 0;
      data.set(new Uint8Array(chunk), offset);
      if (stats) stats.assetCacheCopyMs += performance.now() - begin;
      offset += chunk.byteLength;
      progress(offset, manifest.size);
    }
    // The bytes are already verified: failing to record that must not discard them.
    if (!trusted) try { await store.putMeta(verifiedMeta(manifest)); } catch (_) {}
    return data.buffer;
  }
  // An install only writes to storage, so it never allocates the whole package.
  // Most of the package is text: the packed copy is a separate file, because a
  // server cannot compress an HTTP Range. Any problem falls back to the Range.
  async function fetchPacked(expected,range,fetchData,received){
    if(!expected.packed||typeof DecompressionStream!=='function')return null;
    let counted=0;
    try{
      const response=await fetchData({...range,packed:expected.packed});
      if(!response.ok||!response.body)throw Error('Packed game data unavailable.');
      const counter=new TransformStream({transform(part,controller){counted+=part.byteLength;received(part.byteLength);controller.enqueue(part);}});
      const reader=response.body.pipeThrough(counter).pipeThrough(new DecompressionStream('gzip')).getReader();
      const bytes=new Uint8Array(expected.size);let at=0;
      for(;;){
        const {done,value}=await reader.read();
        if(done)break;
        if(at+value.byteLength>expected.size){await reader.cancel();throw Error('Packed game data is too long.');}
        bytes.set(value,at);at+=value.byteLength;
      }
      if(at!==expected.size||await hash(bytes)!==expected.sha256)throw Error('Packed game data integrity check failed.');
      return bytes;
    }catch(_){received(0,-counted);return null;} // The bytes did arrive; only the progress goes back.
  }
  const PARALLEL_CHUNKS=4;
  async function fetchIncremental(store,manifest,fetchData,progress,storageFailure,assemble=true){
    let output=assemble?new Uint8Array(manifest.size):null;
    let cache=store,networkBytes=0,done=0,whole=null,next=0,failed=false;
    const total=manifest.chunks.reduce((sum,c)=>sum+(c.packedSize||c.size),0);
    // net: bytes that crossed the network; useful: progress, counted in packed sizes like the total.
    const received=(net,useful=net)=>{networkBytes+=net;done+=useful;progress(Math.max(0,Math.min(total,done)),total,networkBytes);};
    const persist=async op=>{if(cache)try{await op(cache);}catch(error){cache=null;storageFailure(error);}};
    // Invalidate the trusted identity before touching any chunk. An interrupted
    // update can reuse verified chunks later, but can never load mixed versions.
    await persist(s=>s.putMeta({uuid:'installing:'+manifest.uuid}));
    const offsets=[];manifest.chunks.reduce((at,c)=>{offsets.push(at);return at+c.size;},0);
    const load=async i=>{
      const expected=manifest.chunks[i],offset=offsets[i];let chunk;
      if(cache)try{
        const candidate=await cache.getChunk(i);
        if(candidate instanceof ArrayBuffer&&candidate.byteLength===expected.size&&await hash(candidate)===expected.sha256)chunk=new Uint8Array(candidate);
      }catch(error){cache=null;storageFailure(error);}
      if(chunk)received(0,expected.packedSize||expected.size);
      const range={start:offset,end:offset+expected.size-1,uuid:manifest.uuid};
      if(!chunk&&(chunk=await fetchPacked(expected,range,fetchData,received)))
        await persist(s=>s.putChunk(i,chunk.slice().buffer));
      if(!chunk)chunk=await (rangeTurn=rangeTurn.catch(()=>{}).then(()=>loadRange(i,expected,range)));
      if(chunk&&output)output.set(chunk,offset);
    };
    // One at a time: a server without Range answers every request with the whole package.
    let rangeTurn=Promise.resolve();
    const loadRange=async(i,expected,range)=>{
      if(whole||failed)return null;
      const response=await fetchData(range);
      if(!response.ok)throw Error('Game data range download failed.');
      // The server ignored Range: the response itself becomes the only full copy.
      if(response.status===200)output=null;
      const buffer=await response.arrayBuffer();
      if(response.status===200&&buffer.byteLength===manifest.size){
        whole=buffer;
        const all=new Uint8Array(buffer);let begin=0;
        for(let j=0;j<manifest.chunks.length;j++){
          const part=all.subarray(begin,begin+manifest.chunks[j].size);
          if(await hash(part)!==manifest.chunks[j].sha256)throw Error('Game data integrity check failed.');
          await persist(s=>s.putChunk(j,part.slice().buffer));begin+=part.length;
        }
        received(buffer.byteLength,0);return null;
      }
      const contentRange=response.headers.get('content-range');
      if(response.status!==206||contentRange!==`bytes ${range.start}-${range.end}/${manifest.size}`||buffer.byteLength!==expected.size||await hash(buffer)!==expected.sha256)
        throw Error('Game data range integrity check failed.');
      received(expected.size,expected.packedSize||expected.size);
      await persist(s=>s.putChunk(i,buffer.slice(0)));
      return new Uint8Array(buffer);
    };
    const worker=async()=>{while(next<manifest.chunks.length&&!whole&&!failed)await load(next++);};
    // Every worker settles before this returns: nothing may write to storage after a failure is reported.
    const results=await Promise.allSettled(Array.from({length:Math.min(PARALLEL_CHUNKS,manifest.chunks.length)},
      ()=>worker().catch(error=>{failed=true;throw error;})));
    const rejected=results.find(result=>result.status==='rejected');
    if(rejected)throw rejected.reason;
    progress(total,total,networkBytes);
    await persist(s=>s.putMeta(verifiedMeta(manifest)));manifest.lastDownloadBytes=networkBytes;
    return whole||(output?output.buffer:null);
  }
  async function fetchPackage(store, manifest, fetchData, progress = () => {}, storageFailure = () => {}) {
    if(manifest.chunkSize===4*1024*1024)return fetchIncremental(store,manifest,fetchData,progress,storageFailure);
    const data = new Uint8Array(manifest.size);
    const response = await fetchData();
    if (!response.ok || !response.body) throw new Error(`Game data download failed (${response.status}).`);
    const reader = response.body.getReader();
    let cache = store, received = 0, index = 0, verified = 0;
    const persist = async operation => {
      if (!cache) return;
      try { await operation(cache); }
      catch (error) { cache = null; storageFailure(error); }
    };
    try {
      await persist(s => s.remove());
      while (true) {
        const { value, done } = await reader.read();
        if (done) break;
        if (!value || received + value.length > manifest.size) throw new Error('Game data download has an unexpected length.');
        data.set(value, received); received += value.length;
        while (index < manifest.chunks.length && received >= verified + manifest.chunks[index].size) {
          const next = verified + manifest.chunks[index].size;
          const chunk = data.subarray(verified, next);
          if (await hash(chunk) !== manifest.chunks[index].sha256)
            throw new Error('Game data integrity check failed. Please retry Update.');
          // IDB needs a standalone chunk, not the complete package's backing
          // buffer. The copy is transient and bounded to the existing 64 MiB.
          await persist(s => s.putChunk(index, chunk.slice().buffer));
          verified = next; index++;
        }
        progress(received, manifest.size);
      }
      if (received !== manifest.size || index !== manifest.chunks.length) throw new Error('Game data download was incomplete.');
      await persist(s => s.putMeta(verifiedMeta(manifest)));
      return data.buffer;
    } catch (error) {
      try { await reader.cancel(); } catch (_) {}
      throw error;
    } finally { reader.releaseLock(); }
  }
  async function install(store, manifest, fetchData, progress = () => {}) {
    if(manifest.chunkSize===4*1024*1024){
      let failure;await fetchIncremental(store,manifest,fetchData,progress,error=>{failure=error;},false);
      if(failure)throw failure;return;
    }
    // SDK chunk format is kept unchanged. Only one 64 MiB assembly buffer is
    // retained at a time, not a second complete DAT/SPR package in the launcher.
    const response = await fetchData();
    if (!response.ok || !response.body) throw new Error(`Game data download failed (${response.status}).`);
    const reader = response.body.getReader();
    let received = 0, index = 0, offset = 0;
    let buffer = new Uint8Array(manifest.chunks[0].size);
    try {
      await store.remove();
      while (true) {
        const { value, done } = await reader.read();
        if (done) break;
        if (!value || received + value.length > manifest.size) throw new Error('Game data download has an unexpected length.');
        let start = 0;
        while (start < value.length) {
          const count = Math.min(buffer.length - offset, value.length - start);
          buffer.set(value.subarray(start, start + count), offset);
          offset += count; start += count; received += count;
          if (offset === buffer.length) {
            if (await hash(buffer.buffer) !== manifest.chunks[index].sha256)
              throw new Error('Game data integrity check failed. Please retry Update.');
            await store.putChunk(index++, buffer.buffer);
            buffer = index < manifest.chunks.length ? new Uint8Array(manifest.chunks[index].size) : null;
            offset = 0;
          }
          progress(received, manifest.size);
        }
      }
      if (received !== manifest.size || index !== manifest.chunks.length) throw new Error('Game data download was incomplete.');
      // Commit "installed" only after every hash check and IDB write completes.
      await store.putMeta(verifiedMeta(manifest));
    } catch (error) {
      try { await reader.cancel(); } catch (_) {}
      throw error;
    } finally { reader.releaseLock(); }
  }
  return { validateManifest, openStore, state, verify, readPackage, fetchPackage, install, CHUNK_SIZE };
});

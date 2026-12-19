'use strict';
// Monta a pasta publica do Astra Web Mobile a partir de um build mobile:
//   node tools/mobile_release.cjs <build>/dist <saida> <versao>
// Todo arquivo grande leva o proprio hash no nome, entao uma versao nova nunca
// mistura bytes com a anterior e voltar atras e so trocar a pasta.
const fs = require('node:fs');
const path = require('node:path');
const zlib = require('node:zlib');
const { hash, checkSprPages } = require('./browser_bundle.cjs');

const root = path.resolve(__dirname, '..');
const pages = ['launcher.css', 'profile-v4.css', 'profile-v4.js', 'joystick-v4.js', 'launcher.js', 'bootstrap.js',
  'asset-cache.js', 'deferred-assets.js', 'progressive-bridge.js'];
// Usado pela pagina de PC para mandar celulares para esta pasta.
const companions = ['device-redirect.js'];
const emblem = 'data/images/astra-client-emblem.png';
const shared = ['runtime.js', 'spr-pager.js', 'config.js', 'security.js', 'credentials.js'];

const gzip = bytes => zlib.gzipSync(bytes, { level: 9 });
// O Range do HTTP nao aceita compressao, entao cada bloco tambem sai como um arquivo .gz.
function chunksOf(bytes, size, out) {
  const chunks = [];
  for (let at = 0; at < bytes.length; at += size) {
    const slice = bytes.subarray(at, at + size), chunk = { size: slice.length, sha256: hash(slice) };
    if (out) {
      const packed = gzip(slice);
      chunk.packed = 'data/' + chunk.sha256 + '.gz';
      chunk.packedSize = packed.length;
      fs.writeFileSync(path.join(out, chunk.packed), packed);
    }
    chunks.push(chunk);
  }
  return chunks;
}

function release(dist, out, version) {
  if (!/^\d+\.\d+\.\d+$/.test(version)) throw new Error('Versao deve ser x.y.z');
  if (fs.existsSync(out) && fs.readdirSync(out).length) throw new Error('A pasta de saida precisa estar vazia');
  fs.mkdirSync(path.join(out, 'assets'), { recursive: true });
  fs.mkdirSync(path.join(out, 'data'));

  const build = JSON.parse(fs.readFileSync(path.join(dist, 'asset-manifest.json'), 'utf8'));
  const sprites = JSON.parse(fs.readFileSync(path.join(dist, 'spr-manifest.json'), 'utf8'));
  const artwork = JSON.parse(fs.readFileSync(path.join(dist, 'deferred-manifest.json'), 'utf8'));
  const data = fs.readFileSync(path.join(dist, build.file)), dataHash = hash(data);
  if (build.uuid !== 'sha256-' + dataHash) throw new Error('Pacote divergente do manifesto do build');
  const engine = fs.readFileSync(path.join(dist, 'astraclient.js'));
  const wasm = fs.readFileSync(path.join(dist, 'astraclient.wasm'));
  const dataFile = 'astraclient-' + dataHash.slice(0, 16) + '.data';
  const wasmFile = 'astraclient-' + hash(wasm) + '.wasm';
  fs.writeFileSync(path.join(out, dataFile), data);
  fs.writeFileSync(path.join(out, wasmFile), wasm);
  fs.writeFileSync(path.join(out, 'astraclient.js'), engine);

  const spriteHash = sprites.uuid.slice('sha256-'.length);
  const spriteFile = 'sprites-' + spriteHash.slice(0, 16) + '.bin';
  checkSprPages(path.join(dist, sprites.file), sprites);
  fs.copyFileSync(path.join(dist, sprites.file), path.join(out, spriteFile));
  fs.writeFileSync(path.join(out, 'spr-manifest.json'), JSON.stringify({ ...sprites, file: spriteFile }));
  for (const entry of artwork.files) {
    const bytes = fs.readFileSync(path.join(dist, entry.file));
    if (bytes.length !== entry.size || hash(bytes) !== entry.sha256) throw new Error('Arte divergente: ' + entry.path);
    fs.writeFileSync(path.join(out, entry.file), bytes);
  }
  fs.writeFileSync(path.join(out, 'deferred-manifest.json'), JSON.stringify(artwork));

  const chunkSize = 4 * 1024 * 1024, chunks = chunksOf(data, chunkSize, out);
  const deferredBytes = artwork.files.reduce((sum, entry) => sum + entry.size, 0);
  fs.writeFileSync(path.join(out, 'asset-manifest.json'), JSON.stringify({
    schema: 1, version: '8.60', release: version, packageName: build.packageName, uuid: build.uuid,
    file: dataFile, size: data.length, chunkSize, chunks,
    bootPackageBytes: data.length, bootDownloadBytes: chunks.reduce((sum, chunk) => sum + chunk.packedSize, 0), deferredPackageBytes: deferredBytes,
    sprMode: 'paged', sprManifest: 'spr-manifest.json', sprUuid: sprites.uuid,
    engineUuid: hash(Buffer.concat([engine, wasm])), wasmFile,
    artifacts: { [dataFile]: data.length, 'astraclient.js': engine.length, [wasmFile]: wasm.length },
  }, null, 2) + '\n');

  for (const name of pages) fs.copyFileSync(path.join(root, 'browser/mobile', name), path.join(out, name));
  for (const name of shared) fs.copyFileSync(path.join(root, 'browser', name), path.join(out, name));
  for (const name of companions) fs.copyFileSync(path.join(root, 'browser/mobile', name), path.join(out, name));
  fs.copyFileSync(path.join(root, emblem), path.join(out, path.basename(emblem)));
  const bootstrap = path.join(out, 'bootstrap.js'), marker = "ASTRA_ENGINE_VERSION = 'development'";
  const source = fs.readFileSync(bootstrap, 'utf8');
  if (!source.includes(marker)) throw new Error('bootstrap.js sem a versao do motor');
  fs.writeFileSync(bootstrap, source.replace(marker, `ASTRA_ENGINE_VERSION = '${hash(engine).slice(0, 20)}'`));
  let html = fs.readFileSync(path.join(root, 'browser/mobile/mobile.html'), 'utf8');
  for (const name of [...pages, ...shared, 'astraclient.js']) {
    const address = new RegExp('((?:src|href)=")' + name.replace(/[.]/g, '\\.') + '(?:\\?v=[^"]*)?"');
    if (!address.test(html)) throw new Error('A pagina nao carrega ' + name);
    html = html.replace(address, '$1' + name + '?v=' + hash(fs.readFileSync(path.join(out, name))).slice(0, 20) + '"');
  }
  fs.writeFileSync(path.join(out, 'mobile.html'), html);
  // Para servidores com gzip_static: o motor tem 6 MiB e cai para menos de um terco.
  for (const name of fs.readdirSync(out).filter(file => /\.(?:js|css|html|json|wasm)$/.test(file) && file !== 'config.js'))
    fs.writeFileSync(path.join(out, name + '.gz'), gzip(fs.readFileSync(path.join(out, name))));
  return { version, boot: data.length, bootDownload: chunks.reduce((sum, chunk) => sum + chunk.packedSize, 0), wasm: wasm.length, artwork: artwork.files.length, deferredBytes };
}

module.exports = { release, chunksOf };
if (require.main === module) {
  try {
    const [dist, out, version] = process.argv.slice(2);
    if (!dist || !out || !version) throw new Error('Uso: mobile_release.cjs <dist> <saida> <versao>');
    console.log(JSON.stringify(release(path.resolve(dist), path.resolve(out), version), null, 2));
  } catch (error) { console.error(error.message); process.exitCode = 1; }
}

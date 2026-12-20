'use strict';
// Lista explicita e auditoria dos bytes efetivamente incluidos; nunca avalia JS do pacote.
const fs = require('node:fs');
const path = require('node:path');
const zlib = require('node:zlib');
const crypto = require('node:crypto');
const { spawnSync } = require('node:child_process');
const forbidden = /(?:^|\/)(?:\.git|\.env(?:\.[^/]*)?|config\.otml|test-secret\.invalid|.*\.(?:pem|key|pfx|p12|sql|dump|bak|backup|log|tmp|old|psd|pdb|exe|dll|obj))$/i;
const hash = bytes => crypto.createHash('sha256').update(bytes).digest('hex');
function writeIfChanged(file, contents) {
  if (fs.existsSync(file) && fs.readFileSync(file).equals(Buffer.from(contents))) return;
  fs.writeFileSync(file, contents);
}
const textAsset = name => /\.(?:lua|js|cjs|json|otml|otui|otmod|otfi|cfg|html|txt|cpp|h|yml|yaml|xml|ini|toml|cmake|ps1|sh|md|pem|key|sql)$/.test(name) ||
  /(?:^|\/)\.env(?:\.[^/]*)?$/.test(name);
function stagingDirectory(root, binary) {
  const source = path.resolve(root), build = path.resolve(binary);
  const relative = path.relative(source, build);
  if (relative && (relative === '..' || relative.startsWith('..' + path.sep) || path.isAbsolute(relative)))
    return path.join(build, 'web-assets');
  // O diretorio de build padrao/CI fica dentro do checkout. O staging nao pode ficar ali.
  return path.join(path.dirname(source), '.astra-web-assets-' + hash(Buffer.from(build)).slice(0, 12));
}
function copyAsset(original, destination) {
  const source = fs.statSync(original);
  const old = fs.existsSync(destination) ? fs.statSync(destination) : null;
  if (old && old.size === source.size && Math.abs(old.mtimeMs - source.mtimeMs) < 1) return false;
  fs.copyFileSync(original, destination);
  fs.utimesSync(destination, source.atime, source.mtime);
  return true;
}
function validName(name) {
  if (typeof name !== 'string' || /[\\:\x00-\x1f]/.test(name) ||
      name.startsWith('/') || name.split('/').some(x => !x || x === '.' || x === '..' || x.toLowerCase() === '.git') || forbidden.test(name))
    throw new Error('Caminho proibido no pacote: ' + String(name));
  return name;
}
function metadata(source) {
  const match = /loadPackage\(\s*(\{\s*"?files"?\s*:)/.exec(source);
  if (!match) throw new Error('Indice de preload Emscripten ausente');
  const start = match.index + match[0].indexOf('{');
  let quoted = false, escaped = false, depth = 0;
  for (let end = start; end < source.length; ++end) {
    const c = source[end];
    if (quoted) { if (escaped) escaped = false; else if (c === '\\') escaped = true; else if (c === '"') quoted = false; }
    else if (c === '"') quoted = true;
    else if (c === '{') depth++;
    else if (c === '}' && --depth === 0) {
      return JSON.parse(source.slice(start, end + 1).replace(/"(?:[^"\\]|\\.)*"|[A-Za-z_]\w*(?=\s*:)/g,
        token => token.startsWith('"') ? token : JSON.stringify(token)));
    }
  }
  throw new Error('Indice truncado');
}
function secretFindings(name, bytes) {
  if (!textAsset(name)) return [];
  const lines = bytes.toString('utf8').split(/\r?\n/);
  const findings = [];
  for (let i = 0; i < lines.length; ++i) {
    if (/-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----|\bAKIA[0-9A-Z]{16}\b|\bgh[pousr]_[A-Za-z0-9]{30,}\b/.test(lines[i]))
      findings.push({ file: name, line: i + 1, rule: 'private-key-or-token' });
    // Somente valores literais, nao nomes de variavel/comentarios. Nunca imprime o valor.
    if (!/^\s*(?:--|\/\/)/.test(lines[i]) &&
        /\b(?:db_password|api_secret|api_key|access_token|refresh_token)\b["']?\s*[:=]\s*["'][^"']{8,}["']/i.test(lines[i]))
      findings.push({ file: name, line: i + 1, rule: 'literal-sensitive-value' });
    if (!/^\s*(?:--|\/\/|#)/.test(lines[i]) && /https?:\/\/[^\s"'\/]+:[^\s"'\/@]+@/.test(lines[i]))
      findings.push({ file: name, line: i + 1, rule: 'url-credentials' });
  }
  return findings;
}
function inventory(root, policy) {
  const names = policy.files.map(validName);
  if (new Set(names).size !== names.length) throw new Error('Entradas duplicadas na lista');
  return names;
}
// Uma politica pode partir de outra ("extends"), assim um arquivo novo do
// cliente de PC entra tambem no celular e o perfil mobile nunca fica para tras.
function loadPolicy(file) {
  const policy = JSON.parse(fs.readFileSync(file, 'utf8'));
  if (!policy.extends) return policy;
  if (path.basename(policy.extends) !== policy.extends) throw new Error('Politica base invalida');
  const base = loadPolicy(path.join(path.dirname(file), policy.extends));
  const merged = { ...base, ...policy, files: [...new Set([...base.files, ...(policy.files || [])])] };
  delete merged.extends;
  return merged;
}

const CRC_TABLE = Array.from({ length: 256 }, (_, n) => {
  for (let k = 0; k < 8; ++k) n = n & 1 ? 0xedb88320 ^ (n >>> 1) : n >>> 1;
  return n >>> 0;
});
function pngChunk(type, data) {
  const body = Buffer.concat([Buffer.from(type, 'latin1'), data]);
  let crc = 0xffffffff;
  for (const byte of body) crc = CRC_TABLE[(crc ^ byte) & 255] ^ (crc >>> 8);
  const out = Buffer.alloc(body.length + 8);
  out.writeUInt32BE(data.length, 0);
  body.copy(out, 4);
  out.writeUInt32BE((crc ^ 0xffffffff) >>> 0, body.length + 4);
  return out;
}
function pngInfo(bytes) {
  if (bytes.length < 33 || bytes.readUInt32BE(0) !== 0x89504e47 || bytes.toString('latin1', 12, 16) !== 'IHDR')
    throw new Error('PNG invalido');
  const actl = bytes.indexOf('acTL', 33, 'latin1'), idat = bytes.indexOf('IDAT', 33, 'latin1');
  return { width: bytes.readUInt32BE(16), height: bytes.readUInt32BE(20),
    frames: actl > 0 && actl < idat ? bytes.readUInt32BE(actl + 4) : 1 };
}
// Imagem transparente do mesmo tamanho (e tambem animada, se a original for):
// o layout fica certo antes de a arte verdadeira chegar.
function pngStandIn(info) {
  const header = Buffer.alloc(13);
  header.writeUInt32BE(info.width, 0); header.writeUInt32BE(info.height, 4);
  header.set([8, 6, 0, 0, 0], 8);
  const pixels = zlib.deflateSync(Buffer.alloc((info.width * 4 + 1) * info.height), { level: 9 });
  const chunks = [Buffer.from('89504e470d0a1a0a', 'hex'), pngChunk('IHDR', header)];
  if (info.frames > 1) {
    const control = Buffer.alloc(8); control.writeUInt32BE(2, 0);
    const frame = sequence => {
      const data = Buffer.alloc(26);
      data.writeUInt32BE(sequence, 0); data.writeUInt32BE(info.width, 4); data.writeUInt32BE(info.height, 8);
      data.writeUInt16BE(1, 20); data.writeUInt16BE(10, 22);
      return pngChunk('fcTL', data);
    };
    const second = Buffer.alloc(4 + pixels.length); second.writeUInt32BE(2, 0); pixels.copy(second, 4);
    chunks.push(pngChunk('acTL', control), frame(0), pngChunk('IDAT', pixels), frame(1), pngChunk('fdAT', second));
  } else chunks.push(pngChunk('IDAT', pixels));
  chunks.push(pngChunk('IEND', Buffer.alloc(0)));
  return Buffer.concat(chunks);
}

const DEFERRED_LIST = 'browser-deferred.txt';
// The same limits browser/mobile/deferred-assets.js enforces. A file the browser
// would refuse (a space in its name, a huge image) stays in the boot package:
// one refused entry rejects the whole artwork manifest and the client cannot start.
const deferrableName = name => /^(data|modules|mods)\/[\w./-]+\.png$/.test(name) && !name.includes('..');
const MAX_DEFERRED_BYTES = 32 * 1024 * 1024;
const deferrableImage = bytes => {
  let size;
  try { size = pngInfo(bytes); } catch (_) { return false; } // Not a readable PNG: keep it in the package.
  const { width, height } = size;
  return width > 0 && width <= 8192 && height > 0 && height <= 8192 && width * height <= 16777216;
};
function deferredNames(root, policy) {
  if (!policy.deferred) return [];
  const { minBytes, prefixes, keep = [] } = policy.deferred;
  return policy.files.filter(name => name.endsWith('.png') && !keep.includes(name) && deferrableName(name) &&
    prefixes.some(prefix => name.startsWith(prefix)) && fs.statSync(path.join(root, name)).size >= minBytes &&
    fs.statSync(path.join(root, name)).size <= MAX_DEFERRED_BYTES && deferrableImage(fs.readFileSync(path.join(root, name)))).sort();
}
const deferredList = names => names.map(name => '/' + name + '\n').join('');
function writeDeferred(root, policy, dist) {
  const assets = path.join(dist, 'assets');
  fs.rmSync(assets, { recursive: true, force: true });
  fs.mkdirSync(assets, { recursive: true });
  const files = deferredNames(root, policy).map(name => {
    const bytes = fs.readFileSync(path.join(root, name)), sha256 = hash(bytes), info = pngInfo(bytes);
    fs.writeFileSync(path.join(assets, sha256 + '.png'), bytes);
    return { path: '/' + name, file: 'assets/' + sha256 + '.png', size: bytes.length, sha256,
      width: info.width, height: info.height };
  });
  fs.writeFileSync(path.join(dist, 'deferred-manifest.json'), JSON.stringify({ schema: 1, files }, null, 2) + '\n');
  return files;
}

function canonicalOutput(target) {
  const remaining = [];
  let existing = path.resolve(target);
  while (!fs.existsSync(existing)) {
    const parent = path.dirname(existing);
    if (parent === existing) throw new Error('Diretorio de staging sem origem existente');
    remaining.unshift(path.basename(existing));
    existing = parent;
  }
  return path.join(fs.realpathSync(existing), ...remaining);
}
const SPR_PAGE_SIZE = 262144; // 256 KiB demand-paged SPR blocks.

const SPZ_MAGIC = 'SPZ1';
// Cabecalho do Tibia.spr comum (assinatura, total) ou compactado (SPZ1, assinatura, total).
function sprHeader(fd, size) {
  const header = Buffer.alloc(12);
  if (fs.readSync(fd, header, 0, 12, 0) < 8) throw new Error('Tibia.spr truncado (< 8 bytes)');
  const bytes = header.toString('latin1', 0, 4) === SPZ_MAGIC ? 12 : 8;
  const spriteCount = header.readUInt32LE(bytes - 4);
  if (spriteCount <= 0 || bytes + spriteCount * 4 > size) throw new Error('Tabela de sprites invalida em Tibia.spr');
  return { header: header.subarray(0, bytes), spriteCount };
}

// Converte o Tibia.spr do PC para SPZ1 (ver src/client/spritepack.h): cerca de um
// terco do tamanho, com cada sprite ainda legivel sozinho.
function compactSpr(source, target) {
  const bytes = fs.readFileSync(source);
  if (bytes.toString('latin1', 0, 4) === SPZ_MAGIC) throw new Error('Tibia.spr ja esta compactado');
  const count = bytes.readUInt32LE(4), tableStart = 12 + count * 4, out = fs.openSync(target, 'w');
  try {
    const table = Buffer.alloc(count * 4);
    let at = tableStart, pending = [], pendingBytes = 0;
    const flush = () => { if (pendingBytes) fs.writeSync(out, Buffer.concat(pending), 0, pendingBytes, at - pendingBytes); pending = []; pendingBytes = 0; };
    for (let i = 0; i < count; ++i) {
      const from = bytes.readUInt32LE(8 + i * 4);
      if (!from) continue;
      const size = bytes.readUInt16LE(from + 3), runs = bytes.subarray(from + 5, from + 5 + size);
      if (runs.length !== size) throw new Error('Sprite ' + (i + 1) + ' fora do arquivo');
      const packed = zlib.deflateSync(runs, { level: 9 }), stored = packed.length < size ? packed : runs;
      const head = Buffer.alloc(4); head.writeUInt16LE(stored.length, 0); head.writeUInt16LE(size, 2);
      table.writeUInt32LE(at, i * 4);
      pending.push(head, stored); pendingBytes += 4 + stored.length; at += 4 + stored.length;
      if (pendingBytes > 8388608) flush();
    }
    flush();
    const head = Buffer.alloc(12); head.write(SPZ_MAGIC, 'latin1'); bytes.copy(head, 4, 0, 8);
    fs.writeSync(out, head, 0, 12, 0); fs.writeSync(out, table, 0, table.length, 12);
    return { count, before: bytes.length, after: at };
  } finally { fs.closeSync(out); }
}

function extractSprIndex(sprFilePath) {
  const fd = fs.openSync(sprFilePath, 'r');
  try {
    const stat = fs.fstatSync(fd);
    const { header, spriteCount } = sprHeader(fd, stat.size);
    const start = header.length, tableBytes = spriteCount * 4;
    const out = Buffer.allocUnsafe(start + tableBytes + 4);
    header.copy(out, 0);
    let readTotal = 0;
    while (readTotal < tableBytes) {
      const n = fs.readSync(fd, out, start + readTotal, tableBytes - readTotal, start + readTotal);
      if (n <= 0) throw new Error('Leitura incompleta da tabela de sprites');
      readTotal += n;
    }
    out.writeUInt32LE(stat.size >>> 0, start + tableBytes);
    return out;
  } finally {
    fs.closeSync(fd);
  }
}

function writeSprIndexIfChanged(sprFilePath, destIdxPath) {
  const idxBytes = extractSprIndex(sprFilePath);
  if (fs.existsSync(destIdxPath)) {
    const existing = fs.readFileSync(destIdxPath);
    if (existing.equals(idxBytes)) return idxBytes;
  }
  fs.mkdirSync(path.dirname(destIdxPath), { recursive: true });
  fs.writeFileSync(destIdxPath, idxBytes);
  return idxBytes;
}

function buildSprManifest(sprFilePath, pageSize = SPR_PAGE_SIZE) {
  const fd = fs.openSync(sprFilePath, 'r');
  try {
    const stat = fs.fstatSync(fd);
    const { header, spriteCount } = sprHeader(fd, stat.size);
    const indexBytes = header.length + spriteCount * 4;

    const totalDigest = crypto.createHash('sha256');
    const hashes = [];
    const buf = Buffer.allocUnsafe(pageSize);
    let offset = 0;
    while (offset < stat.size) {
      const toRead = Math.min(pageSize, stat.size - offset);
      let got = 0;
      while (got < toRead) {
        const n = fs.readSync(fd, buf, got, toRead - got, offset + got);
        if (n <= 0) throw new Error('Leitura incompleta de Tibia.spr ao gerar spr-manifest.json');
        got += n;
      }
      const slice = buf.subarray(0, toRead);
      totalDigest.update(slice);
      hashes.push(crypto.createHash('sha256').update(slice).digest('hex'));
      offset += toRead;
    }
    return {
      schema: 1,
      version: '8.60',
      file: 'Tibia.spr',
      size: stat.size,
      pageSize,
      spriteCount,
      indexBytes,
      uuid: 'sha256-' + totalDigest.digest('hex'),
      hashes,
    };
  } finally {
    fs.closeSync(fd);
  }
}

function sha256File(filePath) {
  const fd = fs.openSync(filePath, 'r');
  try {
    const hash = crypto.createHash('sha256');
    const buf = Buffer.alloc(1024 * 1024);
    let n;
    while ((n = fs.readSync(fd, buf, 0, buf.length, null)) > 0) {
      hash.update(buf.subarray(0, n));
    }
    return 'sha256-' + hash.digest('hex');
  } finally {
    fs.closeSync(fd);
  }
}

function preparePagedSpr(thingsRoot, profileDist) {
  const srcSpr = path.join(thingsRoot, 'Tibia.spr');
  if (!fs.existsSync(srcSpr)) throw new Error('Asset obrigatorio ausente: Tibia.spr');
  fs.mkdirSync(profileDist, { recursive: true });
  const dstSpr = path.join(profileDist, 'Tibia.spr');
  const manifestPath = path.join(profileDist, 'spr-manifest.json');
  const sprStat = fs.statSync(srcSpr);

  // Verify actual content hash so same-size/same-mtime edits or interrupted copies
  // can never leave a stale public Tibia.spr or mismatched spr-manifest.json.
  let existingManifest = null;
  if (fs.existsSync(manifestPath)) {
    try {
      const parsed = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
      if (parsed && parsed.schema === 1 && parsed.size === sprStat.size && parsed.pageSize === SPR_PAGE_SIZE &&
          typeof parsed.uuid === 'string' && parsed.uuid.startsWith('sha256-')) {
        existingManifest = parsed;
      }
    } catch (_) {}
  }

  const srcUuid = sha256File(srcSpr);
  const dstMatches = fs.existsSync(dstSpr) && fs.statSync(dstSpr).size === sprStat.size && sha256File(dstSpr) === srcUuid;
  if (dstMatches && existingManifest && existingManifest.uuid === srcUuid) {
    return existingManifest;
  }

  // Invalidate manifest BEFORE replacing Tibia.spr so an interrupted build can never reuse old hashes.
  if (fs.existsSync(manifestPath)) {
    fs.unlinkSync(manifestPath);
  }
  if (!dstMatches) {
    const tmpSpr = dstSpr + '.tmp.' + process.pid;
    try {
      fs.copyFileSync(srcSpr, tmpSpr);
      fs.utimesSync(tmpSpr, sprStat.atime, sprStat.mtime);
      fs.renameSync(tmpSpr, dstSpr);
    } finally { fs.rmSync(tmpSpr, { force: true }); }
  }
  const sprManifest = buildSprManifest(dstSpr);
  const tmpManifest = manifestPath + '.tmp.' + process.pid;
  try {
    fs.writeFileSync(tmpManifest, JSON.stringify(sprManifest, null, 2) + '\n');
    fs.renameSync(tmpManifest, manifestPath);
  } finally { fs.rmSync(tmpManifest, { force: true }); }
  return sprManifest;
}

function stage(root, policy, target, things) {
  const names = inventory(root, policy);
  const realRoot = fs.realpathSync(root) + path.sep;
  const output = canonicalOutput(target);
  const relative = path.relative(realRoot, output);
  if (relative !== '..' && !relative.startsWith('..' + path.sep) && !path.isAbsolute(relative))
    throw new Error('Staging deve ficar fora da arvore original');
  // Nao apaga diretorios arbitrarios: sobrescreve apenas arquivos explicitamente permitidos.
  fs.mkdirSync(output, { recursive: true });
  const deferred = new Set(deferredNames(root, policy));
  for (const name of names) {
    const original = path.join(root, name);
    if (!fs.realpathSync(original).startsWith(realRoot) || fs.lstatSync(original).isSymbolicLink())
      throw new Error('Arquivo fora da origem permitida: ' + name);
    const findings = textAsset(name) ? secretFindings(name, fs.readFileSync(original)) : [];
    if (findings.length) throw new Error('Possivel segredo: ' + JSON.stringify(findings));
    const destination = path.join(output, name);
    fs.mkdirSync(path.dirname(destination), { recursive: true });
    if (deferred.has(name)) writeIfChanged(destination, pngStandIn(pngInfo(fs.readFileSync(original))));
    else copyAsset(original, destination);
  }
  const pagedSpr = policy.sprMode === 'paged';
  const stagedThings = [];
  for (const name of policy.things) {
    if (!['Tibia.dat', 'Tibia.spr', 'Tibia.otfi', 'Tibia.otml'].includes(name)) throw new Error('Pack inesperado');
    const original = path.join(things, name);
    if (!fs.existsSync(original)) {
      if (name === 'Tibia.dat' || name === 'Tibia.spr') throw new Error('Asset obrigatorio ausente: ' + name);
      continue;
    }
    if (pagedSpr && name === 'Tibia.spr') {
      const idxName = 'data/things/860/Tibia.spr.idx';
      writeSprIndexIfChanged(original, path.join(output, idxName));
      stagedThings.push(idxName);
      continue;
    }
    const destination = path.join(output, 'data/things/860', name);
    fs.mkdirSync(path.dirname(destination), { recursive: true });
    copyAsset(original, destination);
    stagedThings.push('data/things/860/' + name);
  }
  // Sem glob no linker: cada arquivo listado recebe seu proprio caminho virtual.
  const virtual = [...names, ...stagedThings];
  if (policy.deferred) {
    writeIfChanged(path.join(output, DEFERRED_LIST), deferredList([...deferred].sort()));
    virtual.push(DEFERRED_LIST);
  }
  writeIfChanged(path.join(output, 'preload.rsp'), virtual.map(n => '--preload-file="' + path.join(output, n).replaceAll('\\', '/') + '@/' + n + '"').join('\n'));
  writeIfChanged(path.join(output, 'dependencies.cmake'), 'set(ASTRA_WASM_ASSET_FILES\n' +
    [...names.map(n => path.join(root, n)), ...policy.things.map(n => path.join(things, n)).filter(n => fs.existsSync(n))]
      .map(n => '  "' + n.replaceAll('\\', '/') + '"').join('\n') + '\n)\n');
  return virtual;
}
// O manifesto so vale se cada pagina do SPR publicado ainda tiver o hash declarado.
function checkSprPages(file, manifest) {
  const actual = buildSprManifest(file);
  if (actual.uuid !== manifest.uuid || actual.size !== manifest.size ||
      JSON.stringify(actual.hashes) !== JSON.stringify(manifest.hashes))
    throw new Error('Tibia.spr divergente do spr-manifest.json');
}
function audit(dist, policy, sourceRoot, thingsRoot) {
  const pagedSpr = policy.sprMode === 'paged';
  const publicFiles = new Set(['astraclient.html', 'astraclient.js', 'astraclient.wasm', 'astraclient.data',
    'asset-manifest.json', 'browser-bundle-audit.json', 'config.js', 'runtime.js', 'security.js',
    'spr-pager.js', 'bootstrap.js', 'asset-cache.js', 'launcher.js', 'launcher.css', 'launcher-background.png',
    'astra-client-emblem.png']);
  if (pagedSpr) {
    publicFiles.add('Tibia.spr');
    publicFiles.add('spr-manifest.json');
  }
  const deferred = new Set(sourceRoot ? deferredNames(sourceRoot, policy) : []);
  if (policy.deferred) {
    const manifest = JSON.parse(fs.readFileSync(path.join(dist, 'deferred-manifest.json'), 'utf8'));
    if (sourceRoot && deferredList([...deferred].sort()) !== deferredList(manifest.files.map(f => f.path.slice(1))))
      throw new Error('Lista de arte sob demanda divergente');
    const published = new Set(fs.readdirSync(path.join(dist, 'assets')));
    for (const entry of manifest.files) {
      if (hash(fs.readFileSync(path.join(dist, entry.file))) !== entry.sha256) throw new Error('Arte divergente: ' + entry.path);
      if (sourceRoot && hash(fs.readFileSync(path.join(sourceRoot, entry.path.slice(1)))) !== entry.sha256)
        throw new Error('Arte desatualizada: ' + entry.path);
      published.delete(path.basename(entry.file));
    }
    if (published.size) throw new Error('Arte publica inesperada: ' + [...published][0]);
  }
  for (const file of fs.readdirSync(dist)) {
    const full = path.join(dist, file);
    if (policy.deferred && (file === 'assets' || file === 'deferred-manifest.json')) continue;
    if (!publicFiles.has(file) || !fs.lstatSync(full).isFile())
      throw new Error('Arquivo publico inesperado: ' + file);
    if (textAsset(file)) {
      const findings = secretFindings(file, fs.readFileSync(full));
      if (findings.length) throw new Error('Possivel segredo publico: ' + JSON.stringify(findings));
    }
  }
  const meta = metadata(fs.readFileSync(path.join(dist, 'astraclient.js'), 'utf8'));
  const bytes = fs.readFileSync(path.join(dist, 'astraclient.data'));
  if (meta.remote_package_size !== bytes.length) throw new Error('Tamanho do pacote divergente');
  const allowedThings = policy.things.map(n => (pagedSpr && n === 'Tibia.spr') ? 'data/things/860/Tibia.spr.idx' : 'data/things/860/' + n);
  const allowed = new Set([...policy.files, ...allowedThings, ...(policy.deferred ? [DEFERRED_LIST] : [])]);
  const seen = new Set(), report = [];
  let offset = 0;
  for (const entry of meta.files) {
    const name = validName(entry.filename.replace(/^\//, ''));
    if (!allowed.has(name) || seen.has(name)) throw new Error('Arquivo inesperado ou duplicado: ' + name);
    if (!Number.isSafeInteger(entry.start) || !Number.isSafeInteger(entry.end) ||
        entry.start !== offset || entry.end < entry.start || entry.end > bytes.length) throw new Error('Offsets invalidos: ' + name);
    const body = bytes.subarray(entry.start, entry.end);
    const secrets = secretFindings(name, body);
    if (secrets.length) throw new Error('Possivel segredo no pacote: ' + JSON.stringify(secrets));
    if (sourceRoot) {
      if (policy.deferred && name === DEFERRED_LIST) {
        if (body.toString() !== deferredList([...deferred].sort())) throw new Error('Conteudo divergente da origem: ' + name);
      } else if (deferred.has(name)) {
        if (!pngStandIn(pngInfo(fs.readFileSync(path.join(sourceRoot, name)))).equals(body))
          throw new Error('Imagem provisoria divergente: ' + name);
      } else if (pagedSpr && name === 'data/things/860/Tibia.spr.idx') {
        const expectedIdx = extractSprIndex(path.join(thingsRoot, 'Tibia.spr'));
        if (hash(expectedIdx) !== hash(body)) throw new Error('Conteudo divergente da origem: ' + name);
      } else {
        const original = name.startsWith('data/things/860/')
          ? path.join(thingsRoot, path.basename(name)) : path.join(sourceRoot, name);
        if (hash(fs.readFileSync(original)) !== hash(body)) throw new Error('Conteudo divergente da origem: ' + name);
      }
    }
    report.push({ file: name, size: body.length, sha256: hash(body) });
    seen.add(name); offset = entry.end;
  }
  if (offset !== bytes.length) throw new Error('Bytes nao descritos pelo indice');
  const requiredSpr = pagedSpr ? 'data/things/860/Tibia.spr.idx' : 'data/things/860/Tibia.spr';
  for (const name of [...policy.files, 'data/things/860/Tibia.dat', requiredSpr, ...(policy.deferred ? [DEFERRED_LIST] : [])])
    if (!seen.has(name)) throw new Error('Arquivo permitido obrigatorio ausente: ' + name);
  if (pagedSpr) {
    const sprManifestFile = path.join(dist, 'spr-manifest.json');
    const sprFile = path.join(dist, 'Tibia.spr');
    if (!fs.existsSync(sprManifestFile) || !fs.existsSync(sprFile))
      throw new Error('Perfil paged SPR requer Tibia.spr e spr-manifest.json no dist');
    const sprManifest = JSON.parse(fs.readFileSync(sprManifestFile, 'utf8'));
    if (sprManifest.schema !== 1 || sprManifest.version !== '8.60' || sprManifest.file !== 'Tibia.spr' ||
        sprManifest.size !== fs.statSync(sprFile).size ||
        !Array.isArray(sprManifest.hashes) ||
        sprManifest.hashes.length !== Math.ceil(sprManifest.size / sprManifest.pageSize))
      throw new Error('spr-manifest.json invalido');
    checkSprPages(sprFile, sprManifest);
    const packedIndex = report.find(entry => entry.file === requiredSpr);
    if (hash(extractSprIndex(sprFile)) !== packedIndex.sha256) throw new Error('Tibia.spr divergente do indice empacotado');
  }
  return { schema: 1, sprMode: pagedSpr ? 'paged' : 'bundled', packageBytes: bytes.length, packageSha256: hash(bytes), fileCount: report.length, files: report };
}
function scan(root) {
  const listed = spawnSync('git', ['ls-files', '--cached', '--others', '--exclude-standard', '-z'], { cwd: root, encoding: 'utf8' });
  if (listed.status !== 0) throw new Error('Falha ao inventariar o repositorio');
  const findings = [];
  for (const file of listed.stdout.split('\0').filter(Boolean)) {
    // Fixtures ficticias de seguranca sao deliberadas; nao se publicam no .data.
    if (file.startsWith('.github/tests/') || file.startsWith('browser/tests/')) continue;
    if (textAsset(file)) findings.push(...secretFindings(file, fs.readFileSync(path.join(root, file))));
  }
  return findings;
}
module.exports = { compactSpr, loadPolicy, pngInfo, pngStandIn, writeDeferred, hash, metadata, stage, audit, validName, secretFindings, scan, stagingDirectory, extractSprIndex, buildSprManifest, checkSprPages, preparePagedSpr };
if (require.main === module) {
  try {
    const [mode, root, policyFile, target, things] = process.argv.slice(2);
    if (mode === 'stage-path') { console.log(stagingDirectory(root, policyFile)); process.exit(0); }
    if (mode === 'prepare-spr') {
      const sprManifest = preparePagedSpr(path.resolve(root), path.resolve(policyFile));
      console.log('SPR paginado pronto: ' + sprManifest.hashes.length + ' paginas de ' + sprManifest.pageSize + ' bytes (' + sprManifest.size + ' bytes)');
      process.exit(0);
    }
    if (mode === 'compact-spr') {
      console.log(JSON.stringify(compactSpr(path.resolve(root), path.resolve(policyFile))));
      process.exit(0);
    }
    if (mode === 'prepare-deferred') {
      const files = writeDeferred(path.resolve(root), loadPolicy(policyFile), path.resolve(target));
      console.log('Arte sob demanda: ' + files.length + ' imagens, ' + files.reduce((sum, f) => sum + f.size, 0) + ' bytes');
      process.exit(0);
    }
    const policy = mode === 'scan' ? null : loadPolicy(policyFile);
    if (mode === 'scan') {
      const findings = scan(path.resolve(root));
      console.log(JSON.stringify({ findings }, null, 2));
      if (findings.length) process.exitCode = 1;
    } else if (mode === 'stage') console.log('Arquivos web permitidos: ' + stage(path.resolve(root), policy, target, things).length);
    else if (mode === 'audit') {
      const report = audit(target, policy, root, things);
      fs.writeFileSync(path.join(target, 'browser-bundle-audit.json'), JSON.stringify(report, null, 2) + '\n');
      console.log('Auditoria do pacote: PASS, ' + report.fileCount + ' arquivos, ' + report.packageBytes + ' bytes');
    } else throw new Error('Modo deve ser stage, audit, scan, stage-path, prepare-spr, prepare-deferred ou compact-spr');
  } catch (error) { console.error(error.message); process.exitCode = 1; }
}

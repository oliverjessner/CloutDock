#!/usr/bin/env node
'use strict';

const {spawnSync} = require('node:child_process');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const {inflateSync} = require('node:zlib');
const {parseArgs} = require('node:util');
const {withPublishLock} = require('./cleanup.cjs');

const PROJECT = path.resolve(__dirname, '..');
const WIDTH = 1280, HEIGHT = 1380, MAX_PNG_BYTES = 16 * 1024 * 1024;
const SCREENS = Object.freeze([
  Object.freeze({id: 'overview', nativeFile: 'overview.png', file: 'native-german-thousands.png', description: 'German account overview with fixed demo measurements'}),
  Object.freeze({id: 'settings', nativeFile: 'settings.png', file: 'settings.png', description: 'German Settings with the current app version'}),
]);

function selectScreens(only) {
  if (only === undefined) return [...SCREENS];
  const ids = (Array.isArray(only) ? only : [only]).flatMap(value => String(value).split(','));
  if (!ids.length || ids.some(id => !SCREENS.some(screen => screen.id === id)) || new Set(ids).size !== ids.length) {
    throw new Error('Choose unique screenshot IDs: overview,settings');
  }
  return SCREENS.filter(screen => ids.includes(screen.id));
}

function runCommand(command, args, options = {}) {
  const result = spawnSync(command, args, {cwd: options.cwd, env: options.env, shell: false,
    encoding: 'utf8', stdio: options.inherit ? 'inherit' : 'pipe', maxBuffer: 8 * 1024 * 1024,
    timeout: options.timeout ?? 180_000});
  if (result.error) throw new Error(`Could not run ${command}: ${result.error.message}`, {cause: result.error});
  if (result.status !== 0) throw new Error(`${command} failed: ${(result.stderr || result.stdout || result.signal || result.status).toString().trim()}`);
  return result.stdout || '';
}

const crcTable = Uint32Array.from({length: 256}, (_, value) => {
  for (let bit = 0; bit < 8; bit++) value = value & 1 ? 0xedb88320 ^ value >>> 1 : value >>> 1;
  return value >>> 0;
});
function crc32(bytes) {
  let value = 0xffffffff;
  for (const byte of bytes) value = crcTable[(value ^ byte) & 255] ^ value >>> 8;
  return (value ^ 0xffffffff) >>> 0;
}

function validatePNG(bytes) {
  if (!Buffer.isBuffer(bytes) || bytes.length < 45 || bytes.length > MAX_PNG_BYTES
      || !bytes.subarray(0, 8).equals(Buffer.from('89504e470d0a1a0a', 'hex'))) throw new Error('Screenshot is not a bounded PNG');
  let offset = 8, header = false, ended = false, colorType, sawData = false, dataClosed = false;
  const imageData = [];
  while (offset < bytes.length) {
    if (offset + 12 > bytes.length) throw new Error('Truncated PNG chunk');
    const length = bytes.readUInt32BE(offset), end = offset + 12 + length;
    if (end > bytes.length) throw new Error('Truncated PNG chunk data');
    const type = bytes.toString('ascii', offset + 4, offset + 8);
    const content = bytes.subarray(offset + 8, end - 4);
    if (crc32(bytes.subarray(offset + 4, end - 4)) !== bytes.readUInt32BE(end - 4)) throw new Error('PNG checksum mismatch');
    if (!header && type !== 'IHDR') throw new Error('PNG must begin with IHDR');
    if (type === 'IHDR') {
      if (header || length !== 13 || content.readUInt32BE(0) !== WIDTH || content.readUInt32BE(4) !== HEIGHT
          || content[8] !== 8 || ![2, 6].includes(content[9]) || content[10] !== 0 || content[11] !== 0 || content[12] !== 0) {
        throw new Error(`Screenshot must be a noninterlaced ${WIDTH}×${HEIGHT} RGB/RGBA PNG`);
      }
      header = true; colorType = content[9];
    } else if (type === 'IDAT') {
      if (dataClosed) throw new Error('PNG image chunks must be consecutive');
      sawData = true; imageData.push(content);
    } else {
      if (sawData) dataClosed = true;
      if (type === 'IEND') {
        if (length || !sawData || end !== bytes.length) throw new Error('Invalid PNG end');
        ended = true;
      } else if (!['PLTE', 'cHRM', 'gAMA', 'iCCP', 'sBIT', 'sRGB', 'bKGD', 'hIST', 'tRNS', 'pHYs', 'sPLT', 'tIME', 'iTXt', 'tEXt', 'zTXt', 'eXIf'].includes(type)) {
        throw new Error(`Unexpected PNG chunk: ${type}`);
      }
    }
    offset = end;
  }
  if (!header || !ended) throw new Error('Incomplete PNG');
  const rowBytes = WIDTH * (colorType === 6 ? 4 : 3), expected = (rowBytes + 1) * HEIGHT;
  const decoded = inflateSync(Buffer.concat(imageData), {maxOutputLength: expected});
  if (decoded.length !== expected) throw new Error('PNG pixel data has the wrong length');
  for (let row = 0; row < HEIGHT; row++) if (decoded[row * (rowBytes + 1)] > 4) throw new Error('Invalid PNG row filter');
  return {width: WIDTH, height: HEIGHT, bytes: bytes.length};
}

async function regularBytes(file, optional = false) {
  let info;
  try { info = await fs.lstat(file); } catch (error) { if (optional && error.code === 'ENOENT') return null; throw error; }
  if (!info.isFile() || info.isSymbolicLink() || info.size > MAX_PNG_BYTES) throw new Error(`Expected a bounded regular file: ${file}`);
  return fs.readFile(file);
}
async function directory(file, optional = false) {
  let info;
  try { info = await fs.lstat(file); } catch (error) { if (optional && error.code === 'ENOENT') return false; throw error; }
  if (!info.isDirectory() || info.isSymbolicLink() || await fs.realpath(file) !== file) throw new Error(`Expected a regular directory: ${file}`);
  return true;
}

async function installScreenshots(destination, images, originals, {rename = fs.rename} = {}) {
  await directory(path.dirname(destination));
  if (!await directory(destination, true)) await fs.mkdir(destination);
  const stage = await fs.mkdtemp(path.join(destination, '.capture-'));
  const installed = [];
  let preserveBackups = false;
  try {
    for (const image of images) {
      const current = await regularBytes(path.join(destination, image.file), true), previous = originals.get(image.file);
      if (current === null ? previous !== null : previous === null || !current.equals(previous)) throw new Error(`Screenshot changed during capture: ${image.file}`);
      await fs.writeFile(path.join(stage, `new-${image.file}`), image.data, {flag: 'wx', mode: 0o644});
      if (previous !== null) {
        const mode = (await fs.lstat(path.join(destination, image.file))).mode & 0o777;
        const backup = path.join(stage, `old-${image.file}`);
        await fs.writeFile(backup, previous, {flag: 'wx', mode});
        await fs.chmod(backup, mode);
      }
    }
    try {
      for (const image of images) {
        await rename(path.join(stage, `new-${image.file}`), path.join(destination, image.file));
        installed.push(image);
      }
    } catch (error) {
      const failures = [];
      for (const image of installed.reverse()) {
        try {
          if (originals.get(image.file) === null) await fs.unlink(path.join(destination, image.file));
          else await rename(path.join(stage, `old-${image.file}`), path.join(destination, image.file));
        } catch (restoreError) { failures.push(restoreError); }
      }
      if (failures.length) {
        preserveBackups = true;
        throw new AggregateError([error, ...failures], `Screenshot rollback needs attention; original backups retained in ${stage}`);
      }
      throw error;
    }
  } finally { if (!preserveBackups) await fs.rm(stage, {recursive: true, force: true}); }
}

async function captureScreenshots({root = PROJECT, only, platform = process.platform, run = runCommand,
  environment = process.env, lock = withPublishLock, rename} = {}) {
  const screens = selectScreens(only);
  if (platform !== 'darwin') throw new Error('Native screenshots require macOS 14 or newer.');
  root = await fs.realpath(root);
  const pkg = JSON.parse(await fs.readFile(path.join(root, 'package.json'), 'utf8'));
  if (pkg.name !== 'cloutdock' || !/^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/.test(pkg.version)) throw new Error('Screenshots require the CloutDock project and a stable version.');
  return lock(root, {purpose: 'screenshots', token: environment.CLOUTDOCK_PUBLISH_LOCK_TOKEN}, async () => {
    const docs = path.join(root, 'docs'), destination = path.join(docs, 'screenshots');
    await directory(docs); await directory(destination, true);
    const originals = new Map();
    for (const screen of screens) originals.set(screen.file, await regularBytes(path.join(destination, screen.file), true));
    const env = {...environment};
    if (!env.DEVELOPER_DIR) {
      try { await fs.access('/Applications/Xcode.app/Contents/Developer'); env.DEVELOPER_DIR = '/Applications/Xcode.app/Contents/Developer'; } catch { /* xcrun reports a missing toolchain. */ }
    }
    const buildArgs = ['swift', 'build', '--package-path', root, '--configuration', 'release'];
    await run('/usr/bin/xcrun', buildArgs, {cwd: root, env, inherit: true});
    const binPath = String(await run('/usr/bin/xcrun', [...buildArgs, '--show-bin-path'], {cwd: root, env})).trim();
    if (!path.isAbsolute(binPath) || binPath.includes('\n')) throw new Error('Swift returned an invalid binary directory');
    const binDirectory = await fs.realpath(binPath), buildRoot = await fs.realpath(path.join(root, '.build'));
    if (!binDirectory.startsWith(buildRoot + path.sep)) throw new Error('Swift screenshot binary must belong to this checkout');
    const binary = path.join(binDirectory, 'CloutDock'), resourceBundle = path.join(binDirectory, 'CloutDock_CloutDock.bundle');
    const binaryInfo = await fs.lstat(binary);
    if (!binaryInfo.isFile() || binaryInfo.isSymbolicLink()) throw new Error('Swift screenshot executable must be a regular file');
    await directory(resourceBundle);
    await directory(path.join(resourceBundle, 'Contents', 'Resources', 'BrandAssets'));
    await regularBytes(path.join(resourceBundle, 'Contents', 'Resources', 'de.lproj', 'Localizable.strings'));
    const temporary = await fs.mkdtemp(path.join(os.tmpdir(), 'cloutdock-screenshots-'));
    try {
      // A minimal private bundle gives Bundle.main the release version and
      // Bundle.module its resources, without starting the normal app workflow.
      const contents = path.join(temporary, 'CloutDock.app', 'Contents');
      await fs.mkdir(path.join(contents, 'MacOS'), {recursive: true});
      await fs.mkdir(path.join(contents, 'Resources'));
      await fs.copyFile(binary, path.join(contents, 'MacOS', 'CloutDock'));
      await fs.chmod(path.join(contents, 'MacOS', 'CloutDock'), 0o755);
      await fs.cp(resourceBundle, path.join(contents, 'Resources', 'CloutDock_CloutDock.bundle'), {recursive: true});
      let plist = await fs.readFile(path.join(root, 'Resources', 'Info.plist'), 'utf8');
      if (!/<key>CFBundleShortVersionString<\/key>\s*<string>[^<]*<\/string>/.test(plist)) throw new Error('Missing app version metadata');
      plist = plist.replace(/(<key>CFBundleShortVersionString<\/key>\s*<string>)[^<]*(<\/string>)/,
        (_match, opening, closing) => opening + pkg.version + closing);
      await fs.writeFile(path.join(contents, 'Info.plist'), plist);
      const output = path.join(temporary, 'images');
      await fs.mkdir(output, {mode: 0o700});
      const nativeEnvironment = {...env, TZ: 'Europe/Vienna'};
      for (const name of ['CLOUTDOCK_DATA_DIR', 'CLOUTDOCK_ENGINE_PATH', 'CLOUTDOCK_NODE_PATH', 'CLOUTDOCK_PUBLISH_LOCK_TOKEN']) delete nativeEnvironment[name];
      const stdout = await run(path.join(contents, 'MacOS', 'CloutDock'),
        ['--capture-screenshots', '--output-dir', output, '--only', screens.map(screen => screen.id).join(',')],
        {cwd: root, env: nativeEnvironment, timeout: 30_000});
      let report;
      try { report = JSON.parse(String(stdout)); } catch (error) { throw new Error('Native capture returned no valid result', {cause: error}); }
      if (!report || report.scale !== 2 || !Array.isArray(report.screenshots) || report.screenshots.length !== screens.length
          || screens.some(screen => !report.screenshots.some(item => item && item.id === screen.id && item.file === screen.nativeFile
            && item.width === WIDTH && item.height === HEIGHT))) throw new Error('Native capture did not complete the selected screenshots');
      const images = [];
      for (const screen of screens) {
        const data = await regularBytes(path.join(output, screen.nativeFile));
        const info = validatePNG(data);
        images.push({...screen, data, ...info});
      }
      await installScreenshots(destination, images, originals, {rename});
      return {screenshots: images.map(({id, file, width, height, bytes}) => ({id, file: path.join(destination, file), width, height, bytes})), scale: 2};
    } finally { await fs.rm(temporary, {recursive: true, force: true}); }
  });
}

async function main() {
  const {values} = parseArgs({options: {list: {type: 'boolean'}, only: {type: 'string', multiple: true}, help: {type: 'boolean'}}});
  if (values.help) {
    console.log('Usage: npm run screenshots -- [--list | --only overview,settings]\n\nCaptures the real native overview and Settings with isolated, fixed demo data.\nRequires macOS 14+ and Xcode. Does not launch the normal app or read its data.');
    return;
  }
  const screens = selectScreens(values.only);
  if (values.list) { console.log(screens.map(screen => `${screen.id}\t docs/screenshots/${screen.file}\t${screen.description}`).join('\n')); return; }
  console.log(JSON.stringify(await captureScreenshots({only: values.only}), null, 2));
}

module.exports = {SCREENS, selectScreens, validatePNG, crc32, installScreenshots, captureScreenshots};
if (require.main === module) main().catch(error => { console.error(`Screenshots failed: ${error.message}`); process.exitCode = 1; });

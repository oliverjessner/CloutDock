'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const {deflateSync} = require('node:zlib');
const {spawnSync} = require('node:child_process');
const {SCREENS, selectScreens, validatePNG, crc32, captureScreenshots} = require('../screenshots.cjs');

const WIDTH = 1280, HEIGHT = 1380;
const OVERVIEW = 'native-german-thousands.png', SETTINGS = 'settings.png';

// Deliberately independent of the production lookup-table CRC. The standard
// check vector and IEND CRC below guard the fixture generator itself.
function fixtureCRC(bytes) {
  let accumulator = 0xffffffff;
  for (const byte of bytes) {
    accumulator ^= byte;
    for (let bit = 0; bit < 8; bit++) {
      accumulator = accumulator & 1 ? (accumulator >>> 1) ^ 0xedb88320 : accumulator >>> 1;
    }
  }
  return (accumulator ^ 0xffffffff) >>> 0;
}

function chunk(type, content = Buffer.alloc(0)) {
  const name = Buffer.from(type, 'ascii');
  const output = Buffer.alloc(12 + content.length);
  output.writeUInt32BE(content.length, 0);
  name.copy(output, 4);
  content.copy(output, 8);
  output.writeUInt32BE(fixtureCRC(Buffer.concat([name, content])), output.length - 4);
  return output;
}

function png({width = WIDTH, height = HEIGHT, colorType = 6, bitDepth = 8, interlace = 0,
  tone = 32, filter = 0, raw, compressed, dataChunks} = {}) {
  const header = Buffer.alloc(13);
  header.writeUInt32BE(width, 0); header.writeUInt32BE(height, 4);
  header[8] = bitDepth; header[9] = colorType; header[12] = interlace;
  if (!compressed && !dataChunks) {
    if (!raw) {
      const stride = width * (colorType === 6 ? 4 : 3) + 1;
      raw = Buffer.alloc(stride * height, tone);
      for (let row = 0; row < height; row++) raw[row * stride] = filter;
    }
    compressed = deflateSync(raw);
  }
  return Buffer.concat([Buffer.from('89504e470d0a1a0a', 'hex'), chunk('IHDR', header),
    ...(dataChunks || [chunk('IDAT', compressed)]), chunk('IEND')]);
}

const freshOverview = png({tone: 41}), freshSettings = png({tone: 79, colorType: 2});

async function fixture(t, options = {}) {
  const created = await fs.mkdtemp(path.join(os.tmpdir(), 'cloutdock-shot-test-'));
  const root = await fs.realpath(created); // /var may be an alias on macOS.
  t.after(() => fs.rm(root, {recursive: true, force: true}));
  const destination = path.join(root, 'docs', 'screenshots');
  const bin = path.join(root, '.build', 'fixture-architecture', 'release');
  const resourceBundle = path.join(bin, 'CloutDock_CloutDock.bundle');
  await fs.mkdir(destination, {recursive: true});
  await fs.mkdir(path.join(root, 'Resources'));
  await fs.mkdir(path.join(resourceBundle, 'Contents', 'Resources', 'BrandAssets'), {recursive: true});
  await fs.mkdir(path.join(resourceBundle, 'Contents', 'Resources', 'de.lproj'));
  await fs.writeFile(path.join(root, 'package.json'), JSON.stringify({name: 'cloutdock', version: '0.3.0', private: true}));
  const sourcePlist = '<?xml version="1.0"?><plist><dict>\n<key>CFBundleShortVersionString</key>\n<string>9.9.9</string>\n<key>CFBundleVersion</key>\n<string>99</string>\n</dict></plist>';
  await fs.writeFile(path.join(root, 'Resources', 'Info.plist'), sourcePlist);
  await fs.writeFile(path.join(bin, 'CloutDock'), 'fixture release binary', {mode: 0o755});
  await fs.writeFile(path.join(resourceBundle, 'Contents', 'Resources', 'BrandAssets', 'fixture.pdf'), 'local fixture logo');
  await fs.writeFile(path.join(resourceBundle, 'Contents', 'Resources', 'de.lproj', 'Localizable.strings'), '"fixture" = "Deutsch";');
  const originals = {[OVERVIEW]: Buffer.from('original overview image'), [SETTINGS]: Buffer.from('original settings image')};
  for (const [file, bytes] of Object.entries(originals)) await fs.writeFile(path.join(destination, file), bytes);
  const calls = [], locks = [];
  const state = {nativeBinary: null, nativeOutput: null, nativeManifest: null};
  const environment = {PATH: '/fixture/tools', DEVELOPER_DIR: '/fixture/Xcode', TZ: 'Pacific/Auckland',
    CLOUTDOCK_DATA_DIR: '/untouched/user-data', CLOUTDOCK_ENGINE_PATH: '/untouched/user-engine',
    CLOUTDOCK_NODE_PATH: '/untouched/user-node', CLOUTDOCK_PUBLISH_LOCK_TOKEN: 'outer-publish-token'};
  const lock = async (directory, settings, operation) => {
    locks.push({directory, ...settings});
    return operation('fixture-owned-lock');
  };
  const run = async (command, args, settings) => {
    calls.push({command, args: [...args], ...settings});
    if (command === '/usr/bin/xcrun') {
      assert.deepEqual(args.slice(0, 6), ['swift', 'build', '--package-path', root, '--configuration', 'release']);
      assert.equal(settings.cwd, root);
      if (options.buildFailure) throw new Error('injected Swift build failure');
      return args.includes('--show-bin-path') ? (options.binPath || bin) + '\n' : '';
    }
    assert.equal(path.basename(command), 'CloutDock');
    assert.ok(command.endsWith(path.join('CloutDock.app', 'Contents', 'MacOS', 'CloutDock')));
    state.nativeBinary = command;
    assert.equal(settings.cwd, root);
    assert.deepEqual(args.slice(0, 2), ['--capture-screenshots', '--output-dir']);
    assert.equal(args[3], '--only');
    state.nativeOutput = args[args.indexOf('--output-dir') + 1];
    const ids = args[args.indexOf('--only') + 1].split(',');
    assert.equal(settings.timeout, 30_000);
    assert.equal(settings.env.TZ, 'Europe/Vienna');
    assert.equal(settings.env.DEVELOPER_DIR, environment.DEVELOPER_DIR);
    for (const name of ['CLOUTDOCK_DATA_DIR', 'CLOUTDOCK_ENGINE_PATH', 'CLOUTDOCK_NODE_PATH', 'CLOUTDOCK_PUBLISH_LOCK_TOKEN']) {
      assert.equal(Object.hasOwn(settings.env, name), false, `${name} must not reach the native fixture process`);
    }
    assert.notEqual(settings.env, environment);
    assert.equal(await fs.readFile(command, 'utf8'), 'fixture release binary');
    assert.equal((await fs.stat(command)).mode & 0o777, 0o755);
    assert.equal((await fs.stat(state.nativeOutput)).mode & 0o777, 0o700);
    const contents = path.resolve(command, '..', '..');
    const plist = await fs.readFile(path.join(contents, 'Info.plist'), 'utf8');
    assert.match(plist, /<key>CFBundleShortVersionString<\/key>\s*<string>0\.3\.0<\/string>/);
    assert.match(plist, /<key>CFBundleVersion<\/key>\s*<string>0\.3\.0<\/string>/);
    assert.doesNotMatch(plist, /\$1|9\.9\.9/);
    assert.equal(await fs.readFile(path.join(contents, 'Resources', 'CloutDock_CloutDock.bundle', 'Contents', 'Resources', 'BrandAssets', 'fixture.pdf'), 'utf8'), 'local fixture logo');
    assert.match(await fs.readFile(path.join(contents, 'Resources', 'CloutDock_CloutDock.bundle', 'Contents', 'Resources', 'de.lproj', 'Localizable.strings'), 'utf8'), /Deutsch/);
    if (options.nativeFailure) throw new Error('injected native capture failure');
    if (options.beforeImages) await options.beforeImages({root, destination, output: state.nativeOutput});
    for (const id of ids) {
      const bytes = id === 'overview' ? freshOverview : options.badSettings ? freshSettings.subarray(0, -1) : freshSettings;
      if (options.symlinkOutput && id === 'overview') await fs.symlink(path.join(destination, OVERVIEW), path.join(state.nativeOutput, 'overview.png'));
      else await fs.writeFile(path.join(state.nativeOutput, `${id}.png`), bytes);
    }
    state.nativeManifest = {scale: 2, screenshots: ids.map(id => ({id, file: `${id}.png`, width: WIDTH, height: HEIGHT}))};
    if (options.report) return options.report(state.nativeManifest);
    return JSON.stringify(state.nativeManifest);
  };
  const capture = extra => captureScreenshots({root, platform: 'darwin', run, environment, lock, ...extra});
  return {root, destination, bin, resourceBundle, originals, sourcePlist, calls, locks, state, environment, capture};
}

async function assertOriginals(item) {
  for (const [name, data] of Object.entries(item.originals)) assert.deepEqual(await fs.readFile(path.join(item.destination, name)), data);
}

test('screen IDs are allowlisted, unique and returned in stable order', () => {
  assert.deepEqual(selectScreens().map(row => row.id), ['overview', 'settings']);
  assert.deepEqual(selectScreens('settings,overview').map(row => row.id), ['overview', 'settings']);
  assert.deepEqual(selectScreens(['settings']).map(row => row.file), [SETTINGS]);
  assert.notEqual(selectScreens(), SCREENS);
  for (const value of ['', [], 'overview,', ['overview', 'overview'], 'settings,unknown', '../overview', ' overview']) {
    assert.throws(() => selectScreens(value), /unique screenshot IDs/);
  }
});

test('PNG fixture and production CRC agree with independent standard vectors', () => {
  for (const [value, expected] of [['123456789', 0xcbf43926], ['IEND', 0xae426082]]) {
    assert.equal(fixtureCRC(Buffer.from(value)), expected);
    assert.equal(crc32(Buffer.from(value)), expected);
  }
  assert.deepEqual(validatePNG(freshOverview), {width: WIDTH, height: HEIGHT, bytes: freshOverview.length});
  assert.deepEqual(validatePNG(freshSettings), {width: WIDTH, height: HEIGHT, bytes: freshSettings.length});
});

test('PNG validation rejects bad dimensions, bit depths and interlacing', () => {
  for (const options of [{width: 640, height: 690}, {width: 0}, {height: HEIGHT - 1}, {bitDepth: 16}, {colorType: 0}, {interlace: 1}]) {
    assert.throws(() => validatePNG(png(options)), /1280×1380 RGB\/RGBA PNG/);
  }
});

test('PNG validation rejects oversized, truncated and checksum-damaged files', () => {
  assert.throws(() => validatePNG(Buffer.alloc(16 * 1024 * 1024 + 1)), /bounded PNG/);
  assert.throws(() => validatePNG(freshOverview.subarray(0, 33)), /bounded PNG/);
  assert.throws(() => validatePNG(freshOverview.subarray(0, -1)), /Truncated PNG chunk/);
  assert.throws(() => validatePNG(freshOverview.subarray(0, -12)), /Incomplete PNG/);
  assert.throws(() => validatePNG(Buffer.concat([freshOverview, Buffer.from('trailing')])), /Invalid PNG end/);
  const wrongSignature = Buffer.from(freshOverview);
  wrongSignature[0] = 0;
  assert.throws(() => validatePNG(wrongSignature), /bounded PNG/);
  const damaged = Buffer.from(freshOverview);
  damaged[41] ^= 1; // First compressed IDAT byte, while retaining its old CRC.
  assert.throws(() => validatePNG(damaged), /checksum mismatch/);
  const oversizedChunk = Buffer.from(freshOverview);
  oversizedChunk.writeUInt32BE(0xffffffff, 33);
  assert.throws(() => validatePNG(oversizedChunk), /Truncated PNG chunk data/);
});

test('PNG validation inflates a bounded raster and checks its length and row filters', () => {
  const expected = (WIDTH * 4 + 1) * HEIGHT;
  assert.throws(() => validatePNG(png({compressed: Buffer.from('not a zlib stream')})), error => error.code === 'Z_DATA_ERROR');
  assert.throws(() => validatePNG(png({raw: Buffer.alloc(expected + 1)})), error => error.code === 'ERR_BUFFER_TOO_LARGE');
  assert.throws(() => validatePNG(png({raw: Buffer.alloc(expected - 1)})), /pixel data has the wrong length/);
  assert.throws(() => validatePNG(png({filter: 5})), /Invalid PNG row filter/);
  const compressed = deflateSync(Buffer.alloc(expected));
  const middle = Math.floor(compressed.length / 2);
  assert.throws(() => validatePNG(png({dataChunks: [chunk('IDAT', compressed.subarray(0, middle)),
    chunk('tEXt', Buffer.from('fixture\0value')), chunk('IDAT', compressed.subarray(middle))]})), /must be consecutive/);
});

test('capture builds the current release and runs only its private versioned bundle with sanitized environment', async t => {
  const item = await fixture(t);
  const result = await item.capture();
  assert.equal(item.calls.length, 3);
  assert.deepEqual(item.calls.slice(0, 2).map(row => row.args.at(-1)), ['release', '--show-bin-path']);
  assert.equal(item.calls[0].inherit, true);
  assert.equal(item.calls[1].inherit, undefined);
  assert.deepEqual(item.locks, [{directory: item.root, purpose: 'screenshots', token: 'outer-publish-token'}]);
  assert.deepEqual(result.screenshots.map(row => ({id: row.id, file: row.file, width: row.width, height: row.height})), [
    {id: 'overview', file: path.join(item.destination, OVERVIEW), width: WIDTH, height: HEIGHT},
    {id: 'settings', file: path.join(item.destination, SETTINGS), width: WIDTH, height: HEIGHT},
  ]);
  assert.deepEqual(await fs.readFile(path.join(item.destination, OVERVIEW)), freshOverview);
  assert.deepEqual(await fs.readFile(path.join(item.destination, SETTINGS)), freshSettings);
  assert.equal(await fs.readFile(path.join(item.root, 'Resources', 'Info.plist'), 'utf8'), item.sourcePlist);
  assert.equal(item.environment.CLOUTDOCK_PUBLISH_LOCK_TOKEN, 'outer-publish-token');
  await assert.rejects(fs.access(item.state.nativeBinary), {code: 'ENOENT'});
  assert.deepEqual((await fs.readdir(item.destination)).sort(), [OVERVIEW, SETTINGS].sort());
});

test('failure of the second PNG validates both before replacing either original', async t => {
  const item = await fixture(t, {badSettings: true});
  await assert.rejects(item.capture(), /Truncated PNG chunk/);
  await assertOriginals(item);
  await assert.rejects(fs.access(item.state.nativeOutput), {code: 'ENOENT'});
  assert.deepEqual((await fs.readdir(item.destination)).sort(), [OVERVIEW, SETTINGS].sort());
});

test('failure installing the second PNG restores the first original with its permissions', async t => {
  const item = await fixture(t);
  await fs.chmod(path.join(item.destination, OVERVIEW), 0o640);
  await fs.chmod(path.join(item.destination, SETTINGS), 0o604);
  const renames = [];
  const rename = async (from, to) => {
    renames.push({from, to});
    if (path.basename(from) === `new-${SETTINGS}`) throw Object.assign(new Error('injected second rename failure'), {code: 'EACCES'});
    await fs.rename(from, to);
  };
  await assert.rejects(item.capture({rename}), /injected second rename failure/);
  await assertOriginals(item);
  assert.equal((await fs.stat(path.join(item.destination, OVERVIEW))).mode & 0o777, 0o640);
  assert.equal((await fs.stat(path.join(item.destination, SETTINGS))).mode & 0o777, 0o604);
  assert.deepEqual(renames.map(row => path.basename(row.from)), [`new-${OVERVIEW}`, `new-${SETTINGS}`, `old-${OVERVIEW}`]);
  assert.deepEqual((await fs.readdir(item.destination)).sort(), [OVERVIEW, SETTINGS].sort());
});

test('a failed first-time installation removes the first newly installed image', async t => {
  const item = await fixture(t);
  await fs.rm(item.destination, {recursive: true});
  const rename = async (from, to) => {
    if (path.basename(from) === `new-${SETTINGS}`) throw new Error('injected new-image rename failure');
    await fs.rename(from, to);
  };
  await assert.rejects(item.capture({rename}), /injected new-image rename failure/);
  assert.deepEqual(await fs.readdir(item.destination), []);
});

test('native and build failures preserve both originals without running a real process', async t => {
  for (const settings of [{buildFailure: true}, {nativeFailure: true}]) {
    const item = await fixture(t, settings);
    await assert.rejects(item.capture(), /injected (Swift build|native capture) failure/);
    await assertOriginals(item);
    if (settings.buildFailure) assert.equal(item.calls.length, 1);
    else await assert.rejects(fs.access(item.state.nativeBinary), {code: 'ENOENT'});
  }
});

test('selecting only the overview leaves the existing settings image unchanged', async t => {
  const item = await fixture(t);
  const result = await item.capture({only: 'overview'});
  assert.deepEqual(result.screenshots.map(row => row.id), ['overview']);
  assert.deepEqual(await fs.readFile(path.join(item.destination, OVERVIEW)), freshOverview);
  assert.deepEqual(await fs.readFile(path.join(item.destination, SETTINGS)), item.originals[SETTINGS]);
  assert.equal(item.calls[2].args.at(-1), 'overview');
});

test('a manually changed original during capture is preserved and prevents installation', async t => {
  const manual = Buffer.from('manual edit made while capture was running');
  const item = await fixture(t, {beforeImages: async ({destination}) => fs.writeFile(path.join(destination, OVERVIEW), manual)});
  await assert.rejects(item.capture(), /Screenshot changed during capture/);
  assert.deepEqual(await fs.readFile(path.join(item.destination, OVERVIEW)), manual);
  assert.deepEqual(await fs.readFile(path.join(item.destination, SETTINGS)), item.originals[SETTINGS]);
  assert.deepEqual((await fs.readdir(item.destination)).sort(), [OVERVIEW, SETTINGS].sort());
});

test('malformed native output and incomplete manifests cannot replace documentation images', async t => {
  for (const report of [() => 'not JSON', () => 'null', value => JSON.stringify({...value, scale: 1}),
    value => JSON.stringify({...value, screenshots: value.screenshots.slice(0, 1)}),
    value => JSON.stringify({...value, screenshots: [value.screenshots[0], value.screenshots[0]]}),
    value => JSON.stringify({...value, screenshots: [null, value.screenshots[1]]}),
    value => JSON.stringify({...value, screenshots: value.screenshots.map(row => ({...row, file: 'wrong.png'}))}),
    value => JSON.stringify({...value, screenshots: value.screenshots.map(row => ({...row, width: 640}))})]) {
    const item = await fixture(t, {report});
    await assert.rejects(item.capture(), /Native capture (returned no valid result|did not complete)/);
    await assertOriginals(item);
  }
});

test('symbolic links in documentation destinations are rejected before invoking the build', async t => {
  for (const target of ['docs', 'screenshots', 'image']) {
    const item = await fixture(t);
    const outside = path.join(item.root, 'unrelated');
    await fs.mkdir(outside);
    const marker = path.join(outside, 'untouched.png');
    await fs.writeFile(marker, 'unrelated file');
    if (target === 'docs') {
      await fs.rename(path.join(item.root, 'docs'), path.join(item.root, 'real-docs'));
      await fs.symlink(path.join(item.root, 'real-docs'), path.join(item.root, 'docs'), 'dir');
    } else if (target === 'screenshots') {
      await fs.rename(item.destination, path.join(item.root, 'real-screenshots'));
      await fs.symlink(outside, item.destination, 'dir');
    } else {
      await fs.unlink(path.join(item.destination, OVERVIEW));
      await fs.symlink(marker, path.join(item.destination, OVERVIEW));
    }
    await assert.rejects(item.capture(), /Expected a (regular directory|bounded regular file)/);
    assert.equal(item.calls.length, 0);
    assert.equal(await fs.readFile(marker, 'utf8'), 'unrelated file');
  }
});

test('a linked generated PNG and a build directory outside the checkout are rejected', async t => {
  const linked = await fixture(t, {symlinkOutput: true});
  await assert.rejects(linked.capture(), /Expected a bounded regular file/);
  await assertOriginals(linked);
  const outside = await fixture(t);
  const otherBin = path.join(outside.root, 'other-build');
  await fs.mkdir(otherBin);
  const calls = [];
  await assert.rejects(captureScreenshots({root: outside.root, platform: 'darwin', environment: outside.environment,
    lock: async (_root, _settings, operation) => operation(),
    run: async (_command, args) => { calls.push(args); return args.includes('--show-bin-path') ? otherBin : ''; }}), /must belong to this checkout/);
  assert.equal(calls.length, 2);
  await assertOriginals(outside);
});

test('symbolic links replacing the release binary or its resource bundle cannot be captured', async t => {
  for (const kind of ['binary', 'resource']) {
    const item = await fixture(t);
    const source = kind === 'binary' ? path.join(item.bin, 'CloutDock') : item.resourceBundle;
    const saved = source + '-real';
    await fs.rename(source, saved);
    await fs.symlink(saved, source, kind === 'binary' ? 'file' : 'dir');
    const expectedError = kind === 'binary'
      ? /^Swift screenshot executable must be a regular file$/
      : /^Expected a regular directory:/;
    await assert.rejects(item.capture(), {name: 'Error', message: expectedError});
    assert.equal(item.calls.length, 2, 'Only the injected build/path probes may run before source validation fails');
    assert.equal(item.state.nativeBinary, null);
    await assertOriginals(item);
  }
});

test('the literal npm publish guard refuses immediately, including a dry-run lifecycle environment', async t => {
  const root = await fs.mkdtemp(path.join(os.tmpdir(), 'cloutdock-publish-refusal-'));
  t.after(() => fs.rm(root, {recursive: true, force: true}));
  const project = path.resolve(__dirname, '../..');
  const manifest = JSON.parse(await fs.readFile(path.join(project, 'package.json'), 'utf8'));
  assert.equal(manifest.private, true);
  assert.equal(manifest.scripts.prepublishOnly, 'node scripts/refuse-npm-publish.cjs');
  const result = spawnSync(process.execPath, [path.join(project, 'scripts/refuse-npm-publish.cjs')], {
    cwd: root, encoding: 'utf8', env: {PATH: root, npm_lifecycle_event: 'prepublishOnly', npm_config_dry_run: 'true'}, timeout: 5000,
  });
  assert.equal(result.error, undefined);
  assert.equal(result.status, 1);
  assert.match(result.stderr, /Use npm run publish/);
  assert.equal(result.stdout, '');
  assert.deepEqual(await fs.readdir(root), [], 'Refusal must not build, write screenshots or start a publisher');
});

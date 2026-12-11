'use strict';

const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { buildPackage } = require('../package-macos.cjs');

const SOURCE_COMMIT = 'a'.repeat(40);

function fixture(t, options = {}) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'cloutdock-package-test space-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  fs.writeFileSync(path.join(root, 'package.json'), JSON.stringify({ version: '0.1.0' }));
  const app = path.join(root, 'dist', 'CloutDock.app');
  const executables = [
    'Contents/MacOS/CloutDock', 'Contents/MacOS/runtime/node',
    'Contents/Resources/engine/node_modules/fetchary/.fetchary-browsers/chrome/mac_arm-158.0.0/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing',
  ];
  for (const relative of ['Contents/Info.plist', ...executables]) {
    const filename = path.join(app, relative);
    fs.mkdirSync(path.dirname(filename), { recursive: true });
    fs.writeFileSync(filename, 'unchanged fixture');
  }
  const calls = [];
  const context = {
    root, app, calls, sourceCommit: SOURCE_COMMIT,
    release: path.join(root, 'dist', 'releases', 'v0.1.0'),
    ...options,
  };
  context.run = async (command, args, settings) => {
    calls.push({ command, args, settings });
    assert.equal(settings.cwd, root);
    if (command === '/usr/bin/plutil') return { stdout: args[1] === 'CFBundleShortVersionString' ? context.bundleVersion ?? '0.1.0'
      : args[1] === 'CFBundleVersion' ? context.buildVersion ?? '0.1.0' : 'CloutDock', stderr: '' };
    if (command === '/usr/bin/lipo') return { stdout: context.architectureFor?.(args[1]) ?? 'arm64', stderr: '' };
    if (command === '/usr/bin/codesign') {
      assert.deepEqual(args, ['--verify', '--deep', '--strict', app]);
      if (context.signatureFailure) throw new Error('signature is invalid');
      return { stdout: '', stderr: '' };
    }
    if (command === '/usr/bin/git') return { stdout: context.sourceCommit, stderr: '' };
    if (command === '/usr/bin/ditto') {
      fs.cpSync(args[0], args[1], { recursive: true });
      return { stdout: '', stderr: '' };
    }
    if (command === '/usr/bin/hdiutil' && args[0] === 'create') {
      const contents = args[args.indexOf('-srcfolder') + 1];
      assert.equal(fs.readlinkSync(path.join(contents, 'Applications')), '/Applications');
      assert.ok(fs.statSync(path.join(contents, 'CloutDock.app', 'Contents', 'MacOS', 'CloutDock')).isFile());
      assert.ok(!args.includes('-ov'), 'Existing disk images must never be overwritten');
      const asset = args[args.indexOf('-o') + 1];
      fs.writeFileSync(asset, context.imageCreationFailure ? 'partial image' : 'controlled disk image fixture');
      if (context.beforeImageComplete) context.beforeImageComplete();
      if (context.imageCreationFailure) throw new Error('controlled disk image failure');
      return { stdout: '', stderr: '' };
    }
    if (command === '/usr/bin/hdiutil' && args[0] === 'verify') {
      if (context.imageVerificationFailure) throw new Error('controlled verification failure');
      return { stdout: '', stderr: '' };
    }
    assert.fail(`Unexpected command: ${command}`);
  };
  context.package = (extra = {}) => buildPackage({ root, run: context.run, platform: 'darwin', architecture: 'arm64', ...extra });
  return context;
}

test('dry-run validates the complete arm64 bundle and existing signature without creating an artifact', async t => {
  const item = fixture(t);
  const result = await item.package({ dryRun: true });
  assert.equal(result.version, '0.1.0');
  assert.equal(result.architecture, 'arm64');
  assert.equal(result.sha256, null);
  assert.equal(result.dryRun, true);
  assert.equal(path.basename(result.assetPath), 'CloutDock-0.1.0-arm64.dmg');
  assert.equal(item.calls.filter(call => call.command === '/usr/bin/lipo').length, 3);
  assert.equal(item.calls.filter(call => call.command === '/usr/bin/codesign').length, 1);
  assert.ok(!item.calls.some(call => call.command === '/usr/bin/hdiutil' || call.command === '/usr/bin/ditto'));
  assert.ok(!fs.existsSync(path.join(item.root, 'dist', 'releases')));
});

test('packaging creates the named artifact, checksum, and release manifest from an unchanged app', async t => {
  const item = fixture(t);
  const before = fs.readFileSync(path.join(item.app, 'Contents', 'Info.plist'));
  const result = await item.package();
  const asset = 'CloutDock-0.1.0-arm64.dmg';
  const hash = crypto.createHash('sha256').update('controlled disk image fixture').digest('hex');
  assert.equal(result.assetPath, path.join(item.release, asset));
  assert.equal(result.sha256, hash);
  assert.deepEqual(JSON.parse(fs.readFileSync(result.manifestPath, 'utf8')), {
    version: '0.1.0', tag: 'v0.1.0', architecture: 'arm64', asset, sourceCommit: SOURCE_COMMIT, sha256: hash,
  });
  assert.equal(fs.readFileSync(path.join(item.release, 'SHA256SUMS'), 'utf8'), `${hash}  ${asset}\n`);
  assert.deepEqual(fs.readFileSync(path.join(item.app, 'Contents', 'Info.plist')), before);
  assert.deepEqual(fs.readdirSync(path.dirname(item.release)), ['v0.1.0']);
  assert.ok(item.calls.some(call => call.command === '/usr/bin/hdiutil' && call.args[0] === 'verify'));
});

test('retry reuses only a checksum-verified artifact from the same commit', async t => {
  const item = fixture(t);
  const first = await item.package();
  item.calls.length = 0;
  const retried = await item.package();
  assert.deepEqual(retried, first);
  assert.ok(!item.calls.some(call => call.command === '/usr/bin/hdiutil' || call.command === '/usr/bin/ditto'));
  item.sourceCommit = 'b'.repeat(40);
  const original = fs.readFileSync(first.assetPath);
  await assert.rejects(item.package(), /sourceCommit does not match/);
  assert.deepEqual(fs.readFileSync(first.assetPath), original);
});

test('a tampered existing asset is preserved and cannot be reused or overwritten', async t => {
  const item = fixture(t);
  const first = await item.package();
  fs.appendFileSync(first.assetPath, 'tampered');
  const tampered = fs.readFileSync(first.assetPath);
  item.calls.length = 0;
  await assert.rejects(item.package(), /checksums do not match/);
  assert.deepEqual(fs.readFileSync(first.assetPath), tampered);
  assert.ok(!item.calls.some(call => call.command === '/usr/bin/hdiutil'));
});

test('a stale bundle version is rejected before image creation', async t => {
  const item = fixture(t, { bundleVersion: '0.0.9' });
  await assert.rejects(item.package(), /built app has version 0\.0\.9/);
  assert.ok(!fs.existsSync(path.join(item.root, 'dist', 'releases')));
});

test('a stale build version is rejected even when the displayed app version matches', async t => {
  const item = fixture(t, { buildVersion: '1' });
  await assert.rejects(item.package(), /built app has build version 1/);
  assert.ok(!fs.existsSync(path.join(item.root, 'dist', 'releases')));
});

test('Node and Chromium must match the arm64 app architecture', async t => {
  for (const wrong of ['runtime/node', 'Google Chrome for Testing']) {
    await t.test(wrong, async subtest => {
      const item = fixture(subtest, { architectureFor: executable => executable.endsWith(wrong) ? 'x86_64' : 'arm64' });
      await assert.rejects(item.package(), /Only arm64 release bundles are supported/);
      assert.ok(!item.calls.some(call => call.command === '/usr/bin/hdiutil'));
    });
  }
});

test('signature verification failure cannot produce a release artifact', async t => {
  const item = fixture(t, { signatureFailure: true });
  await assert.rejects(item.package(), /signature is invalid/);
  assert.ok(!fs.existsSync(path.join(item.root, 'dist', 'releases')));
});

test('a failed image creation leaves inspectable staging files without a published manifest', async t => {
  const item = fixture(t, { imageCreationFailure: true });
  await assert.rejects(item.package(), /Files remain for inspection.*controlled disk image failure/);
  assert.ok(!fs.existsSync(item.release));
  const parent = path.dirname(item.release);
  const [stage] = fs.readdirSync(parent);
  assert.match(stage, /^\.cloutdock-package-v0\.1\.0-/);
  assert.equal(fs.readFileSync(path.join(parent, stage, 'CloutDock-0.1.0-arm64.dmg'), 'utf8'), 'partial image');
  assert.ok(fs.existsSync(path.join(parent, stage, 'contents', 'CloutDock.app')));
});

test('a failed image verification never publishes a manifest', async t => {
  const item = fixture(t, { imageVerificationFailure: true });
  await assert.rejects(item.package(), /controlled verification failure/);
  assert.ok(!fs.existsSync(item.release));
});

test('a concurrently created release directory is preserved without replacing any file', async t => {
  const item = fixture(t);
  item.beforeImageComplete = () => {
    fs.mkdirSync(item.release);
    fs.writeFileSync(path.join(item.release, 'user-file.txt'), 'preserve this');
  };
  await assert.rejects(item.package(), /Files remain for inspection/);
  assert.equal(fs.readFileSync(path.join(item.release, 'user-file.txt'), 'utf8'), 'preserve this');
  assert.deepEqual(fs.readdirSync(item.release), ['user-file.txt']);
});

test('invalid versions and unsupported hosts fail before commands or artifact writes', async t => {
  const item = fixture(t);
  fs.writeFileSync(path.join(item.root, 'package.json'), JSON.stringify({ version: '../../elsewhere' }));
  await assert.rejects(item.package(), /stable numeric X\.Y\.Z/);
  await assert.rejects(item.package({ platform: 'linux' }), /Apple Silicon Mac/);
  assert.equal(item.calls.length, 0);
});

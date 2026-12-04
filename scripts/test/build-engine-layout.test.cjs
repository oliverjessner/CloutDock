'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const path = require('node:path');
const os = require('node:os');
const { createRequire } = require('node:module');
const { assertSourceLayout, stageEngine } = require('../stage-engine.cjs');

async function write(root, relative, contents, options) {
  const filename = path.join(root, relative);
  await fs.mkdir(path.dirname(filename), { recursive: true });
  await fs.writeFile(filename, contents, options);
  return filename;
}

async function fixture(t) {
  const root = await fs.mkdtemp(path.join(os.tmpdir(), 'cloutdock-central-package-'));
  t.after(() => fs.rm(root, { recursive: true, force: true }));
  const manifest = { name: 'cloutdock', version: '0.2.0', private: true,
    dependencies: { fetchary: '3.0.2' }, allowScripts: { 'fetchary@3.0.2': true } };
  const lock = { name: manifest.name, version: manifest.version, lockfileVersion: 3,
    packages: { '': { name: manifest.name, version: manifest.version, dependencies: manifest.dependencies },
      'node_modules/fetchary': { version: '3.0.2', resolved: 'https://registry.npmjs.org/fetchary/-/fetchary-3.0.2.tgz', integrity: 'sha512-fixture' } } };
  await write(root, 'package.json', `${JSON.stringify(manifest, null, 2)}\n`);
  await write(root, 'package-lock.json', `${JSON.stringify(lock, null, 2)}\n`);
  await write(root, 'engine/worker.cjs', "'use strict'; module.exports = { version: require('fetchary').version, helper: require('./lib/helper.cjs') };\n");
  await write(root, 'engine/bridge.cjs', "'use strict'; module.exports = {};\n");
  await write(root, 'engine/lib/helper.cjs', "'use strict'; module.exports = 'local-helper';\n");
  await write(root, 'engine/test/not-a-runtime-file.cjs', 'test fixture only');
  await write(root, 'node_modules/fetchary/package.json', JSON.stringify({ name: 'fetchary', version: '3.0.2', main: 'src/index.cjs' }));
  await write(root, 'node_modules/fetchary/src/index.cjs', "'use strict'; module.exports = { version: '3.0.2' };\n");
  const browser = 'node_modules/fetchary/.fetchary-browsers/chrome/fixture/chrome';
  await write(root, browser, 'bundled browser fixture; never executed', { mode: 0o755 });
  return { root, manifest, lock, browser,
    destination: path.join(root, 'dist', 'CloutDock.app', 'Contents', 'Resources', 'engine') };
}

test('one central manifest stages a self-contained engine whose worker resolves its bundled dependency', async t => {
  const item = await fixture(t);
  await assertSourceLayout(item.root);
  const sourceRequire = createRequire(path.join(item.root, 'engine', 'worker.cjs'));
  assert.equal(await fs.realpath(sourceRequire.resolve('fetchary')), await fs.realpath(path.join(item.root, 'node_modules/fetchary/src/index.cjs')));
  // An existing empty staging directory is safe, unlike an existing app tree.
  await fs.mkdir(item.destination, { recursive: true });
  const result = await stageEngine({ root: item.root, destination: item.destination });
  assert.deepEqual(result, { destination: item.destination, version: '0.2.0', fetcharyVersion: '3.0.2' });
  for (const filename of ['package.json', 'package-lock.json']) {
    assert.deepEqual(await fs.readFile(path.join(item.destination, filename)), await fs.readFile(path.join(item.root, filename)));
  }
  assert.equal(await fs.readFile(path.join(item.destination, 'bridge.cjs'), 'utf8'), "'use strict'; module.exports = {};\n");
  assert.equal(await fs.readFile(path.join(item.destination, item.browser), 'utf8'), 'bundled browser fixture; never executed');
  assert.equal((await fs.stat(path.join(item.destination, item.browser))).mode & 0o777, 0o755);
  await assert.rejects(fs.access(path.join(item.destination, 'test')), { code: 'ENOENT' });

  // Remove only the temporary source fixture. Resolution must still work when
  // the checkout and its installed dependencies are no longer available.
  await fs.rm(path.join(item.root, 'node_modules'), { recursive: true });
  const bundledRequire = createRequire(path.join(item.destination, 'worker.cjs'));
  assert.equal(await fs.realpath(bundledRequire.resolve('fetchary')), await fs.realpath(path.join(item.destination, 'node_modules/fetchary/src/index.cjs')));
  assert.deepEqual(bundledRequire('./worker.cjs'), { version: '3.0.2', helper: 'local-helper' });
});

test('relative browser framework and helper symlinks remain portable after the source tree is removed', async t => {
  const item = await fixture(t);
  const framework = 'node_modules/fetchary/.fetchary-browsers/chrome/fixture/Framework.framework';
  await write(item.root, `${framework}/Versions/A/Framework`, 'framework fixture; never executed');
  const links = [
    { source: `${framework}/Versions/Current`, bundled: `${framework}/Versions/Current`, target: 'A' },
    { source: `${framework}/Framework`, bundled: `${framework}/Framework`, target: 'Versions/Current/Framework' },
    { source: 'engine/lib/helper-link.cjs', bundled: 'lib/helper-link.cjs', target: 'helper.cjs' },
  ];
  for (const link of links) await fs.symlink(link.target, path.join(item.root, link.source));
  // macOS commonly aliases /var to /private/var. Exercise that situation on
  // every platform instead of relying on the machine's temporary-directory path.
  const checkoutAlias = path.join(item.root, 'checkout-alias');
  await fs.symlink(await fs.realpath(item.root), checkoutAlias, 'dir');
  const destination = path.join(checkoutAlias, path.relative(item.root, item.destination));
  await stageEngine({ root: checkoutAlias, destination });
  const realDestination = await fs.realpath(destination);
  assert.notEqual(destination, realDestination, 'the fixture must exercise a directory alias');
  await fs.rm(path.join(item.root, 'node_modules'), { recursive: true });
  await fs.rm(path.join(item.root, 'engine/lib'), { recursive: true });
  for (const link of links) {
    const filename = path.join(destination, link.bundled);
    assert.equal(await fs.readlink(filename), link.target, 'staging must not rewrite a relative link to its checkout path');
    const relative = path.relative(realDestination, await fs.realpath(filename));
    assert.ok(relative && !relative.startsWith('..') && !path.isAbsolute(relative));
  }
  assert.equal(await fs.readFile(path.join(destination, `${framework}/Framework`), 'utf8'), 'framework fixture; never executed');
  assert.equal(createRequire(path.join(destination, 'worker.cjs'))('./lib/helper-link.cjs'), 'local-helper');
});

test('obsolete engine manifests and even an empty nested node_modules block staging without deletion', async t => {
  for (const obsolete of ['engine/package.json', 'engine/package-lock.json', 'engine/node_modules']) {
    await t.test(obsolete, async subtest => {
      const item = await fixture(subtest);
      const filename = path.join(item.root, obsolete);
      if (obsolete.endsWith('node_modules')) await fs.mkdir(filename);
      else await fs.writeFile(filename, 'preserved obsolete source');
      await assert.rejects(Promise.resolve().then(() => assertSourceLayout(item.root)));
      await assert.rejects(Promise.resolve().then(() => stageEngine({ root: item.root, destination: item.destination })));
      assert.ok(await fs.stat(filename));
      await assert.rejects(fs.access(item.destination), { code: 'ENOENT' });
    });
  }
});

test('central metadata mismatches and a missing worker are rejected before creating a bundle', async t => {
  for (const invalid of ['root-name', 'root-version', 'root-dependency', 'locked-release', 'missing-worker']) {
    await t.test(invalid, async subtest => {
      const item = await fixture(subtest);
      if (invalid === 'root-name') item.lock.packages[''].name = 'different-app';
      if (invalid === 'root-version') item.lock.packages[''].version = '0.1.0';
      if (invalid === 'root-dependency') item.lock.packages[''].dependencies = { fetchary: '3.0.1' };
      if (invalid === 'locked-release') item.lock.packages['node_modules/fetchary'].version = '3.0.1';
      await fs.writeFile(path.join(item.root, 'package-lock.json'), JSON.stringify(item.lock));
      if (invalid === 'missing-worker') await fs.rm(path.join(item.root, 'engine/worker.cjs'));
      await assert.rejects(Promise.resolve().then(() => stageEngine({ root: item.root, destination: item.destination })));
      await assert.rejects(fs.access(item.destination), { code: 'ENOENT' });
    });
  }
});

test('staging refuses a nonempty destination and preserves existing content', async t => {
  const item = await fixture(t);
  const marker = await write(item.destination, 'existing-user-file', 'preserve this content');
  await assert.rejects(Promise.resolve().then(() => stageEngine({ root: item.root, destination: item.destination })));
  assert.equal(await fs.readFile(marker, 'utf8'), 'preserve this content');
  await assert.rejects(fs.access(path.join(item.destination, 'package.json')), { code: 'ENOENT' });
});

test('a stale installed Fetchary release cannot be copied into an otherwise consistent bundle', async t => {
  const item = await fixture(t);
  const manifest = path.join(item.root, 'node_modules/fetchary/package.json');
  await fs.writeFile(manifest, JSON.stringify({ name: 'fetchary', version: '3.0.1', main: 'src/index.cjs' }));
  const before = await fs.readFile(manifest);
  await assert.rejects(Promise.resolve().then(() => stageEngine({ root: item.root, destination: item.destination })));
  await assert.rejects(fs.access(item.destination), { code: 'ENOENT' });
  assert.deepEqual(await fs.readFile(manifest), before);
});

test('dangerous source/destination overlaps are rejected without changing project files', async t => {
  const item = await fixture(t);
  const before = await fs.readFile(path.join(item.root, 'package.json'));
  for (const destination of [item.root, path.dirname(item.root), path.join(item.root, 'engine'), path.join(item.root, 'node_modules')]) {
    await assert.rejects(Promise.resolve().then(() => stageEngine({ root: item.root, destination })));
    assert.deepEqual(await fs.readFile(path.join(item.root, 'package.json')), before);
    assert.equal(await fs.readFile(path.join(item.root, 'node_modules/fetchary/src/index.cjs'), 'utf8'), "'use strict'; module.exports = { version: '3.0.2' };\n");
  }
});

test('an absent optional engine/lib directory does not require another source package', async t => {
  const item = await fixture(t);
  await fs.rm(path.join(item.root, 'engine/lib'), { recursive: true });
  await fs.writeFile(path.join(item.root, 'engine/worker.cjs'), "'use strict'; module.exports = require('fetchary');\n");
  await stageEngine({ root: item.root, destination: item.destination });
  await assert.rejects(fs.access(path.join(item.destination, 'lib')), { code: 'ENOENT' });
  assert.deepEqual(createRequire(path.join(item.destination, 'worker.cjs'))('./worker.cjs'), { version: '3.0.2' });
});

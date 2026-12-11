'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const {planVersionSync, applyVersionSync, stampBundleVersion} = require('../release-metadata.cjs');

const VERSION = '1.2.3', PREVIOUS = '1.2.2', SHA = 'a'.repeat(40);
const files = ['package.json', 'package-lock.json', 'Resources/Info.plist', 'docs/changelog.md'];
const plist = '<?xml version="1.0"?><plist version="1.0"><dict>\n'
  + '<key>CFBundleName</key><string>CloutDock</string>\n'
  + '<key>CFBundleShortVersionString</key><string>1.0.0</string>\n'
  + '<key>CFBundleVersion</key><string>1</string>\n</dict></plist>\n';
const history = '# 1.2.2\r\n\r\n- Previous release with hand-written notes.\r\n\r\n# 1.2.1\r\n\r\n- Older history.\r\n';

async function fixture(t, {version = VERSION, changelog = history, ...settings} = {}) {
  const root = await fs.realpath(await fs.mkdtemp(path.join(os.tmpdir(), 'cloutdock-release-metadata-')));
  t.after(() => fs.rm(root, {recursive: true, force: true}));
  await fs.mkdir(path.join(root, 'Resources'));
  await fs.mkdir(path.join(root, 'docs'));
  const manifest = {name: 'cloutdock', version, dependencies: {fetchary: '3.2.1'}};
  const lock = {name: 'cloutdock', version: PREVIOUS, lockfileVersion: 3,
    packages: {'': {name: 'cloutdock', version: PREVIOUS, dependencies: manifest.dependencies},
      'node_modules/fetchary': {version: '3.2.1', resolved: 'https://registry.npmjs.org/fetchary/-/fetchary-3.2.1.tgz', integrity: 'sha512-keep-this'},
      'node_modules/unrelated': {version: PREVIOUS, integrity: 'sha512-keep-this-too'}}};
  await fs.writeFile(path.join(root, 'package.json'), `${JSON.stringify(manifest, null, 4)}\n`);
  await fs.writeFile(path.join(root, 'package-lock.json'), `${JSON.stringify(lock, null, 4)}\n`);
  await fs.writeFile(path.join(root, 'Resources/Info.plist'), plist);
  await fs.writeFile(path.join(root, 'docs/changelog.md'), changelog);
  const calls = [];
  const run = (command, args, options) => {
    calls.push({command, args, options});
    assert.equal(command, 'git');
    assert.equal(options.cwd, root);
    if (args[0] === 'rev-parse') {
      assert.deepEqual(args, ['rev-parse', '--verify', `refs/tags/v${PREVIOUS}^{commit}`]);
      return {status: settings.missingTag ? 128 : 0, stdout: `${SHA}\n`};
    }
    if (args[0] === 'merge-base') {
      assert.deepEqual(args, ['merge-base', '--is-ancestor', SHA, 'HEAD']);
      return {status: settings.unreachableTag ? 1 : 0, stdout: ''};
    }
    assert.deepEqual(args, ['log', '--format=%s', '--no-merges', `${SHA}..HEAD`]);
    return {status: settings.logFailure ? 1 : 0, stdout: settings.subjects ?? 'Update fetchary to 3.2.1\nFix browser cleanup\n'};
  };
  return {root, manifest, lock, calls, run, plan: () => planVersionSync(root, {run})};
}

async function snapshot(root) {
  return Object.fromEntries(await Promise.all(files.map(async relative => [relative, await fs.readFile(path.join(root, relative), 'utf8')])));
}

test('a package-only version bump plans every metadata update without changing files or dependency hashes', async t => {
  const f = await fixture(t), before = await snapshot(f.root);
  const plan = await f.plan();
  assert.deepEqual(await snapshot(f.root), before, 'planning must be safe for publish --dry-run');
  assert.equal(plan.version, VERSION);
  assert.deepEqual(plan.changes.map(change => change.path), ['package-lock.json', 'Resources/Info.plist', 'docs/changelog.md']);
  assert.equal(plan.notes, '# 1.2.3\n\n- Update fetchary to 3.2.1\n- Fix browser cleanup\n');
  const nextLock = JSON.parse(plan.changes.find(change => change.path === 'package-lock.json').after);
  assert.deepEqual(nextLock, {...f.lock, version: VERSION, packages: {...f.lock.packages, '': {...f.lock.packages[''], version: VERSION}}});
  const nextChangelog = plan.changes.find(change => change.path === 'docs/changelog.md').after;
  assert.ok(nextChangelog.endsWith(history), 'all historical release text and CRLF bytes must survive');
  assert.equal(nextChangelog, '# 1.2.3\r\n\r\n- Update fetchary to 3.2.1\r\n- Fix browser cleanup\r\n\r\n' + history);
  assert.match(plan.changes.find(change => change.path === 'Resources/Info.plist').after, /<key>CFBundleVersion<\/key><string>1\.2\.3<\/string>/);
});

test('application preserves file modes and package bytes, then replanning is a write-free no-op', async t => {
  const f = await fixture(t);
  await fs.chmod(path.join(f.root, 'Resources/Info.plist'), 0o640);
  const manifest = await fs.readFile(path.join(f.root, 'package.json'));
  const plan = await f.plan();
  assert.deepEqual(await applyVersionSync(f.root, plan), plan.changes.map(change => change.path));
  assert.deepEqual(await fs.readFile(path.join(f.root, 'package.json')), manifest);
  assert.equal((await fs.stat(path.join(f.root, 'Resources/Info.plist'))).mode & 0o777, 0o640);
  const committed = await snapshot(f.root), second = await f.plan();
  assert.deepEqual(second.changes, []);
  assert.equal(second.notes, plan.notes);
  const mtimes = await Promise.all(files.map(relative => fs.stat(path.join(f.root, relative)).then(info => info.mtimeMs)));
  assert.deepEqual(await applyVersionSync(f.root, second), []);
  assert.deepEqual(await snapshot(f.root), committed);
  assert.deepEqual(await Promise.all(files.map(relative => fs.stat(path.join(f.root, relative)).then(info => info.mtimeMs))), mtimes);
  for (const directory of [f.root, path.join(f.root, 'Resources'), path.join(f.root, 'docs')]) {
    assert.ok((await fs.readdir(directory)).every(name => !name.includes('.release-sync-')), 'staged writes must be cleaned');
  }
});

test('matching manual notes are authoritative and do not query Git', async t => {
  const changelog = '# v1.2.3\n\n## Changes\n\n- Keep this *custom* release text.\n\n' + history;
  const f = await fixture(t, {changelog}), plan = await f.plan();
  assert.equal(plan.notes, '# 1.2.3\n\n## Changes\n\n- Keep this *custom* release text.\n');
  assert.equal(plan.changes.some(change => change.path === 'docs/changelog.md'), false);
  assert.deepEqual(f.calls, []);
});

test('Unreleased notes are promoted without copying or changing old release sections', async t => {
  const unreleased = '# Unreleased\r\n\r\n- A deliberately authored change.\r\n\r\n';
  const f = await fixture(t, {changelog: unreleased + history}), plan = await f.plan();
  assert.equal(plan.notes, '# 1.2.3\n\n- A deliberately authored change.\n');
  assert.equal(plan.changes.find(change => change.path === 'docs/changelog.md').after,
    unreleased.replace('# Unreleased', '# 1.2.3') + history);
  assert.deepEqual(f.calls, []);
});

test('an empty current section is filled from verified commit history without duplicate version headings', async t => {
  const f = await fixture(t, {changelog: '# 1.2.3\n\n' + history}), plan = await f.plan();
  const next = plan.changes.find(change => change.path === 'docs/changelog.md').after;
  assert.equal([...next.matchAll(/^# 1\.2\.3$/gm)].length, 1);
  assert.ok(next.endsWith(history));
  assert.match(plan.notes, /Update fetchary/);
});

test('missing or unreachable prior tags and empty history use a factual release fallback', async t => {
  for (const settings of [{missingTag: true}, {unreachableTag: true}, {subjects: ''}, {subjects: 'publish v1.2.2\n'}]) {
    await t.test(JSON.stringify(settings), async st => {
      const f = await fixture(st, settings), plan = await f.plan();
      assert.equal(plan.notes, '# 1.2.3\n\n- Release v1.2.3.\n');
      assert.ok(plan.changes.find(change => change.path === 'docs/changelog.md').after.endsWith(history));
      if (settings.missingTag || settings.unreachableTag) assert.equal(f.calls.some(call => call.args[0] === 'log'), false);
    });
  }
});

test('empty initial changelogs need no prior tag or invented change description', async t => {
  const f = await fixture(t, {changelog: ''}), plan = await f.plan();
  assert.equal(plan.notes, '# 1.2.3\n\n- Release v1.2.3.\n');
  assert.deepEqual(f.calls, []);
});

test('generated notes use real deduplicated commit subjects and omit generated publication commits', async t => {
  const f = await fixture(t, {subjects: 'Fix redirect handling\npublish v1.2.2\nFix redirect handling\nUpdate dependency\n'});
  assert.equal((await f.plan()).notes, '# 1.2.3\n\n- Fix redirect handling\n- Update dependency\n');
});

test('Git history failures after ancestor validation stop planning without writing a fallback', async t => {
  const f = await fixture(t, {logFailure: true}), before = await snapshot(f.root);
  await assert.rejects(f.plan(), /Could not read release commit subjects/);
  assert.deepEqual(await snapshot(f.root), before);
});

test('rollback, duplicate historical targets and unknown headings are rejected before writes', async t => {
  for (const settings of [
    {version: '1.2.1'},
    {changelog: '# Unreleased\n\n- Future notes.\n\n# 1.2.3\n\n- Previously released.\n'},
    {changelog: '# 1.2.3\n\n- Current notes.\n\n# 1.2.3\n\n- Duplicate notes.\n'},
    {changelog: '# Release notes\n\n- No version heading.\n'},
  ]) await t.test(JSON.stringify(settings), async st => {
    const f = await fixture(st, settings), before = await snapshot(f.root);
    await assert.rejects(f.plan(), /lower the release version|historical version|Unrecognized changelog heading/);
    assert.deepEqual(await snapshot(f.root), before);
  });
});

test('invalid app manifests and lockfile identities are rejected without changing any source', async t => {
  const cases = [
    {file: 'package.json', edit: data => { data.name = 'other'; }},
    {file: 'package.json', edit: data => { data.version = '1.2.3-rc.1'; }},
    {file: 'package-lock.json', edit: data => { data.lockfileVersion = 2; }},
    {file: 'package-lock.json', edit: data => { data.name = 'other'; }},
    {file: 'package-lock.json', edit: data => { data.packages[''].name = 'other'; }},
    {file: 'package-lock.json', edit: data => { delete data.packages['']; }},
    {file: 'package-lock.json', edit: data => { data.packages[''].version = null; }},
  ];
  for (const [index, scenario] of cases.entries()) await t.test(`${scenario.file} ${index}`, async st => {
    const f = await fixture(st), filename = path.join(f.root, scenario.file);
    const data = JSON.parse(await fs.readFile(filename, 'utf8'));
    scenario.edit(data);
    await fs.writeFile(filename, JSON.stringify(data));
    const before = await snapshot(f.root);
    await assert.rejects(f.plan(), /package.json must|valid v3 CloutDock lockfile/);
    assert.deepEqual(await snapshot(f.root), before);
  });
});

test('bundle stamping requires exactly one string for each version key and retains other XML', () => {
  const stamped = stampBundleVersion(plist, VERSION);
  assert.equal(stamped, plist.replace('<string>1.0.0</string>', '<string>1.2.3</string>').replace('<string>1</string>', '<string>1.2.3</string>'));
  for (const malformed of [
    'not an XML property list',
    plist.replace('<key>CFBundleVersion</key><string>1</string>', ''),
    plist.replace('<key>CFBundleVersion</key><string>1</string>', '<key>CFBundleVersion</key><integer>1</integer>'),
    plist.replace('</dict>', '<key>CFBundleVersion</key><string>2</string></dict>'),
    plist.replace('</dict>', '<key>CFBundleShortVersionString</key><string>2.0.0</string></dict>'),
  ]) assert.throws(() => stampBundleVersion(malformed, VERSION), /XML property list|exactly one string/);
});

test('malformed JSON and plist metadata leave all files untouched', async t => {
  for (const relative of ['package-lock.json', 'Resources/Info.plist']) await t.test(relative, async st => {
    const f = await fixture(st);
    await fs.writeFile(path.join(f.root, relative), 'malformed metadata');
    const before = await snapshot(f.root);
    await assert.rejects(f.plan(), /Invalid release metadata JSON|XML property list/);
    assert.deepEqual(await snapshot(f.root), before);
  });
});

test('changed metadata or package version invalidates the entire plan before any synchronized file is replaced', async t => {
  for (const relative of files) await t.test(relative, async st => {
    const f = await fixture(st), plan = await f.plan();
    await fs.appendFile(path.join(f.root, relative), '\n');
    const before = await snapshot(f.root);
    await assert.rejects(applyVersionSync(f.root, plan), /changed during preparation/);
    assert.deepEqual(await snapshot(f.root), before);
  });
});

test('symlinked files and metadata directories cannot redirect planning or applying outside the project', async t => {
  for (const relative of ['package-lock.json', 'Resources/Info.plist', 'docs']) await t.test(relative, async st => {
    const f = await fixture(st), plan = await f.plan();
    const filename = path.join(f.root, relative), moved = `${filename}.preserved`;
    await fs.rename(filename, moved);
    await fs.symlink(moved, filename, relative === 'docs' ? 'dir' : 'file');
    const before = await snapshot(f.root);
    await assert.rejects(f.plan(), /without symbolic links/);
    await assert.rejects(applyVersionSync(f.root, plan), /without symbolic links/);
    assert.deepEqual(await snapshot(f.root), before);
  });
});

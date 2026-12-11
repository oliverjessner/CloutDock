'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const {spawnSync} = require('node:child_process');
const {createHash} = require('node:crypto');
const fs = require('node:fs');
const fsp = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const {publishRelease, verifyRemoteAsset} = require('../publish.cjs');

const INITIAL_HEAD = 'a'.repeat(40), COMMITTED_HEAD = 'b'.repeat(40), OTHER_HEAD = 'c'.repeat(40), PREVIOUS_HEAD = 'e'.repeat(40);
const VERSION = '1.2.3', TAG = `v${VERSION}`, ASSET = `CloutDock-${VERSION}-arm64.dmg`;
const REPO = 'oliverjessner/CloutDock';
const DRAFT_TAG = 'untagged-87cf6f6b0a0b77a68754';
const assetURL = (name, draft = false) => `https://github.com/${REPO}/releases/download/${draft ? DRAFT_TAG : TAG}/${name}`;
const hash = bytes => createHash('sha256').update(bytes).digest('hex');
const okay = stdout => ({status: 0, stdout: stdout || '', stderr: ''});
const failed = stderr => ({status: 1, stdout: '', stderr});

function artifacts(root, head = INITIAL_HEAD) {
  const directory = path.join(root, 'dist/releases', TAG);
  fs.mkdirSync(directory, {recursive: true});
  const contents = Buffer.from('small deterministic DMG fixture\0');
  const manifest = {version: VERSION, tag: TAG, architecture: 'arm64', asset: ASSET, sha256: hash(contents), sourceCommit: head};
  fs.writeFileSync(path.join(directory, ASSET), contents);
  fs.writeFileSync(path.join(directory, 'SHA256SUMS'), `${hash(contents)}  ${ASSET}\n`);
  fs.writeFileSync(path.join(directory, 'manifest.json'), `${JSON.stringify(manifest, null, 2)}\n`);
  return directory;
}

function assetRecord(name, bytes, missingDigest = false, draft = false) {
  return {name, state: 'uploaded', size: bytes.length,
    browser_download_url: assetURL(name, draft),
    ...(missingDigest ? {} : {digest: `sha256:${hash(bytes)}`})};
}

async function fixture(t, settings = {}) {
  const temporary = await fsp.mkdtemp(path.join(os.tmpdir(), 'cloutdock-publish-test-'));
  const root = await fsp.realpath(temporary);
  t.after(() => fsp.rm(root, {recursive: true, force: true}));
  await fsp.mkdir(path.join(root, 'docs'));
  await fsp.mkdir(path.join(root, 'Resources'));
  await fsp.writeFile(path.join(root, 'package.json'), JSON.stringify({name: 'cloutdock', version: VERSION}));
  const metadataVersion = settings.staleMetadata ? '1.2.2' : VERSION;
  const previousChangelog = '# 1.2.2\n\n- Previous release.\n';
  const lock = {name: 'cloutdock', version: metadataVersion, lockfileVersion: 3,
    packages: {'': {name: 'cloutdock', version: metadataVersion},
      'node_modules/fetchary': {version: '3.2.1', resolved: 'https://registry.npmjs.org/fetchary/-/fetchary-3.2.1.tgz', integrity: 'sha512-preserved-fixture'}}};
  await fsp.writeFile(path.join(root, 'package-lock.json'), `${JSON.stringify(lock, null, 2)}\n`);
  await fsp.writeFile(path.join(root, 'Resources/Info.plist'), `<?xml version="1.0"?><plist version="1.0"><dict>\n<key>CFBundleShortVersionString</key><string>${metadataVersion}</string>\n<key>CFBundleVersion</key><string>${metadataVersion}</string>\n<key>CFBundleIdentifier</key><string>at.oliverjessner.cloutdock</string>\n</dict></plist>\n`);
  await fsp.writeFile(path.join(root, 'docs/changelog.md'), settings.staleChangelog
    ? previousChangelog : `# ${VERSION}\n\n- A tested release.\n\n${previousChangelog}`);
  const metadataPaths = ['package-lock.json', 'Resources/Info.plist', 'docs/changelog.md'];
  const metadataContents = () => Object.fromEntries(metadataPaths.map(name => [name, fs.readFileSync(path.join(root, name), 'utf8')]));
  const originalMetadata = metadataContents();
  const screenshotFile = path.join(root, 'docs/screenshots/overview.png');
  await fsp.mkdir(path.dirname(screenshotFile));
  await fsp.writeFile(screenshotFile, 'previous screenshot fixture');
  const state = {head: INITIAL_HEAD, pending: settings.versionBumpOnly ? ' M package.json' : settings.dirty ? ' M README.md' : '', tagCommit: null, tagObject: 'd'.repeat(40), release: null,
    calls: [], events: [], logs: [], waits: [], metadataReads: {}, metadataPhase: 'preflight', remoteBytes: new Map(), downloads: [], ...settings};
  const releaseDirectory = artifacts(root, state.artifactHead || state.head);
  const setRemote = (draft = true) => {
    state.tagCommit ||= state.head;
    state.release = {tag_name: TAG, draft, prerelease: false, published_at: draft ? null : '2026-12-01T10:00:00Z', assets: []};
    for (const name of [ASSET, 'SHA256SUMS', 'manifest.json']) {
      const bytes = fs.readFileSync(path.join(releaseDirectory, name));
      state.remoteBytes.set(name, bytes);
      state.release.assets.push(assetRecord(name, bytes, state.missingDigest, draft));
    }
  };
  if (settings.existingRelease) setRemote(settings.existingRelease === 'draft');
  const afterMutation = (phase, previous) => {
    state.metadataPhase = phase;
    state.staleRelease = structuredClone(previous);
    state.staleReadsRemaining = state.metadataDelays?.[phase] || 0;
  };
  const readRelease = () => {
    const phase = state.metadataPhase;
    state.metadataReads[phase] = (state.metadataReads[phase] || 0) + 1;
    const stale = state.staleReadsRemaining > 0;
    if (stale) state.staleReadsRemaining--;
    state.lookupRelease = stale ? state.staleRelease : state.release;
    return state.lookupRelease;
  };

  const run = (command, args, options = {}) => {
    state.calls.push({command, args: [...args], options});
    const label = `${command} ${args.join(' ')}`;
    state.events.push(label);
    if (settings.failCommand?.(command, args)) return failed('injected command failure');
    if (command === 'git') {
      const key = args.join(' ');
      if (key === 'rev-parse --show-toplevel') return okay(root);
      if (key === 'branch --show-current') return okay(state.branch || 'main');
      if (key === 'remote get-url --all origin' || key === 'remote get-url --push --all origin') return okay(state.origin || `https://github.com/${REPO}.git`);
      if (key === 'rev-parse HEAD') return okay(state.head);
      if (key === 'rev-parse --verify refs/tags/v1.2.2^{commit}') return state.previousTagMissing ? failed('unknown previous tag') : okay(PREVIOUS_HEAD);
      if (key === `merge-base --is-ancestor ${PREVIOUS_HEAD} HEAD`) return {...okay(), status: state.previousTagUnreachable ? 1 : 0};
      if (key === `log --format=%s --no-merges ${PREVIOUS_HEAD}..HEAD`) return okay('Update Fetchary to 3.2.1\nPreserve sessions during refresh\n');
      if (key === 'status --porcelain') return okay(state.pending);
      if (key === 'diff --binary --no-ext-diff --no-textconv HEAD') {
        state.snapshotReads = (state.snapshotReads || 0) + 1;
        if (state.changedRecoveryUntracked && state.snapshotReads > 1) fs.writeFileSync(path.join(root, state.untrackedNames[0]), 'changed untracked contents');
        return okay(state.changedRecoverySnapshot && state.snapshotReads > 1 ? 'different tracked contents' : state.trackedDiff);
      }
      if (key === 'diff --cached --binary --no-ext-diff --no-textconv HEAD') return okay(state.changedRecoveryIndex && state.snapshotReads > 1 ? 'different staged contents' : state.indexDiff);
      if (key === 'ls-files --others --exclude-standard -z') return okay(state.untrackedNames?.length ? `${state.untrackedNames.join('\0')}\0` : '');
      if (key === 'fetch --tags origin main') return okay();
      if (key === 'rev-list --left-right --count HEAD...refs/remotes/origin/main') return okay(state.divergence || '0\t0');
      if (key === `show-ref --verify --quiet refs/tags/${TAG}`) return {...okay(), status: state.tagCommit ? 0 : 1};
      if (key === 'add -A') { state.stagedScreenshot = fs.readFileSync(screenshotFile); state.stagedPending = state.pending; state.stagedMetadata = metadataContents(); return okay(); }
      if (key === 'diff --cached --quiet') return {...okay(), status: state.pending ? 1 : 0};
      if (args[0] === 'commit') {
        state.committedScreenshot = Buffer.from(state.stagedScreenshot);
        state.committedPending = state.stagedPending;
        state.committedMetadata = state.stagedMetadata;
        state.pending = ''; state.head = COMMITTED_HEAD; return okay();
      }
      if (key === `push origin ${state.head}:refs/heads/main`) return okay();
      if (args[0] === 'tag' && args[1] === '-a') { assert.equal(args[3], state.head); state.tagCommit = state.tagChangesDuringPublish ? OTHER_HEAD : state.head; return okay(); }
      if (key === `rev-parse ${TAG}^{commit}`) return okay(state.changedRecoveryTag && state.snapshotReads > 1 ? OTHER_HEAD : state.tagCommit);
      if (key === `rev-parse refs/tags/${TAG}`) return okay(state.tagObject);
      if (key === `push origin ${state.tagObject}:refs/tags/${TAG}`) return okay();
      if (key === `ls-remote --tags origin refs/tags/${TAG} refs/tags/${TAG}^{}`) {
        if (state.remoteTagMissing) return okay();
        const commit = state.remoteTagCommit || state.tagCommit;
        return okay(state.remoteLightweightTag ? `${commit}\trefs/tags/${TAG}\n`
          : `${state.tagObject}\trefs/tags/${TAG}\n${commit}\trefs/tags/${TAG}^{}\n`);
      }
    }
    if (command === 'gh') {
      if (args[0] === 'auth') return okay();
      if (args[0] === 'api') {
        const endpoint = args.find(arg => arg.startsWith('repos/'));
        if (endpoint === `repos/${REPO}/releases/tags/${TAG}`) {
          const release = readRelease();
          if (state.tagAPIError) return failed(state.tagAPIError);
          if (state.metadataTagErrors?.[state.metadataPhase]) return failed(state.metadataTagErrors[state.metadataPhase]);
          if (state.tagAPIBody !== undefined) return okay(state.tagAPIBody);
          if (state.metadataTagBodies?.[state.metadataPhase] !== undefined) return okay(state.metadataTagBodies[state.metadataPhase]);
          return release && !release.draft ? okay(JSON.stringify(release)) : failed('HTTP 404: Not Found');
        }
        if (endpoint === `repos/${REPO}/releases?per_page=100`) {
          assert.ok(args.includes('--paginate'), 'draft lookup must include every release page');
          assert.ok(args.includes('--slurp'), 'release pages must remain separate JSON arrays');
          if (state.listAPIError) return failed(state.listAPIError);
          if (state.metadataListErrors?.[state.metadataPhase]) return failed(state.metadataListErrors[state.metadataPhase]);
          if (state.listAPIBody !== undefined) return okay(state.listAPIBody);
          if (state.metadataListBodies?.[state.metadataPhase] !== undefined) return okay(state.metadataListBodies[state.metadataPhase]);
          const release = state.lookupRelease;
          return okay(JSON.stringify(state.listPages ? state.listPages(release) : [release ? [release] : []]));
        }
      }
      if (args[0] === 'release' && args[1] === 'create') {
        assert.ok(args.includes('--draft'));
        state.releaseNotes = fs.readFileSync(args[args.indexOf('--notes-file') + 1], 'utf8');
        const previous = structuredClone(state.release);
        state.release = {tag_name: TAG, draft: true, prerelease: false, published_at: null, assets: []};
        afterMutation('create', previous);
        return okay();
      }
      if (args[0] === 'release' && args[1] === 'upload') {
        assert.equal(args.includes('--clobber'), false, 'release assets must never be overwritten');
        const name = path.basename(args[3]), bytes = fs.readFileSync(args[3]);
        const previous = structuredClone(state.release);
        state.remoteBytes.set(name, bytes);
        const record = assetRecord(name, bytes, state.missingDigest, state.release.draft);
        if (state.invalidUploadMetadata) record.size += 1;
        state.release.assets.push(record);
        afterMutation(`upload:${name}`, previous);
        if (state.changedCheckoutAfterUpload) state.trackedDiff = 'source changed after an upload';
        return okay();
      }
      if (args[0] === 'release' && args[1] === 'edit') {
        assert.equal(state.release.assets.length, 3, 'all assets must be present before publishing the draft');
        const previous = structuredClone(state.release);
        state.assetsBeforePublication = state.release.assets.map(asset => ({...asset}));
        state.release.draft = false;
        state.release.published_at = '2026-12-01T10:00:00Z';
        for (const asset of state.release.assets) asset.browser_download_url = assetURL(asset.name);
        afterMutation('edit', previous);
        return okay();
      }
      if (args[0] === 'release' && args[1] === 'download') {
        const name = args[args.indexOf('--pattern') + 1], directory = args[args.indexOf('--dir') + 1];
        state.downloads.push(directory);
        let bytes = state.remoteBytes.get(name);
        if (state.corruptDownload) { bytes = Buffer.from(bytes); bytes[0] ^= 0x01; }
        fs.writeFileSync(path.join(directory, name), bytes);
        return okay();
      }
    }
    if (command === 'brew' && args[0] === '--version') return okay('Homebrew fixture');
    if (command === 'ruby' && args[0] === '--version') return okay('ruby fixture');
    if (command === 'xcrun' && args.join(' ') === '--find swift') return okay('/fixture/bin/swift');
    if (command === 'npm' && args.join(' ') === 'run screenshots') {
      assert.equal(options.env?.CLOUTDOCK_PUBLISH_LOCK_TOKEN, 'fixture-publish-lock-token');
      state.metadataAtScreenshots = metadataContents();
      for (const name of metadataPaths) {
        if (state.metadataAtScreenshots[name] !== originalMetadata[name]) {
          state.pending = [state.pending, ` M ${name}`].filter(Boolean).join('\n');
        }
      }
      if (state.screenshotChanges || state.screenshotFailureAfterWrite) {
        fs.writeFileSync(screenshotFile, 'fresh screenshot fixture');
        state.pending = [state.pending, ' M docs/screenshots/overview.png'].filter(Boolean).join('\n');
      }
      return state.screenshotFailureAfterWrite ? failed('injected screenshot capture failure') : okay();
    }
    if (command === 'npm' && args.join(' ') === 'test') return okay();
    if (command === 'xcrun' && args.join(' ') === 'swift test') return okay();
    if (command === 'npm' && args.join(' ') === 'run dist:mac') {
      artifacts(root, state.head);
      if (state.tamperManifest) {
        const filename = path.join(releaseDirectory, 'manifest.json');
        const manifest = JSON.parse(fs.readFileSync(filename, 'utf8'));
        manifest.sourceCommit = OTHER_HEAD;
        fs.writeFileSync(filename, JSON.stringify(manifest));
      }
      if (state.symlinkAsset) {
        const filename = path.join(releaseDirectory, state.symlinkAsset), target = path.join(root, 'original-asset');
        fs.copyFileSync(filename, target);
        fs.unlinkSync(filename);
        fs.symlinkSync(target, filename);
      }
      if (state.dirtyAfterBuild) state.pending = ' M generated-source.swift';
      return okay();
    }
    throw new Error(`Unexpected mocked command: ${label}`);
  };
  const brewModule = {
    async inspectLocalTap(tapDirectory, options) {
      state.events.push('brew:preflight');
      assert.equal(options.version, VERSION);
      assert.equal(options.allowPendingPublication, true);
      if (state.failTapPreflight) throw new Error('injected tap preflight failure');
    },
    async publishBrew(options) {
      state.events.push('brew:publish');
      assert.equal(options.root, root);
      assert.equal(options.version, VERSION);
      assert.equal(state.release.draft, false, 'Homebrew runs after verified GitHub publication');
      if (state.failTap) throw new Error('injected tap publish failure');
      if (state.changedAfterTap) state.head = OTHER_HEAD;
    },
  };
  const cleanupModule = {
    async withPublishLock(directory, options, operation) {
      assert.equal(directory, root); assert.equal(options.purpose, 'publish');
      state.events.push('lock:acquire');
      try { return await operation('fixture-publish-lock-token'); }
      finally { state.events.push('lock:release'); }
    },
    async cleanup(options) {
      state.events.push('cleanup');
      assert.deepEqual(options, {root, apply: true, publishLockToken: 'fixture-publish-lock-token'});
      if (state.failCleanup) throw new Error('injected cleanup failure');
      return {removed: [], dryRun: false};
    },
  };
  const publish = overrides => publishRelease({root, platform: 'darwin', architecture: 'arm64', run,
    wait: async delay => { state.waits.push(delay); state.events.push(`wait:${delay}`); },
    log: message => state.logs.push(message), brewModule, cleanupModule, ...overrides});
  return {root, state, publish, releaseDirectory, screenshotFile, setRemote, originalMetadata, previousChangelog};
}

const commandCalls = (state, command, prefix) => state.calls.filter(call => call.command === command && call.args.slice(0, prefix.length).join(' ') === prefix.join(' '));
const before = (state, earlier, later) => {
  const first = state.events.findIndex(event => event.startsWith(earlier)), second = state.events.findIndex(event => event.startsWith(later));
  assert.ok(first >= 0 && second > first, `${earlier} must happen before ${later}: ${state.events.join('\n')}`);
};
const noCleanup = state => assert.equal(state.events.includes('cleanup'), false);
const noGitPush = state => assert.equal(commandCalls(state, 'git', ['push']).length, 0);
const noReleaseMutation = state => assert.equal(state.calls.some(call => call.command === 'gh' && call.args[0] === 'release' && ['create', 'upload', 'edit'].includes(call.args[1])), false);

async function tree(root, relative = '') {
  const result = [];
  for (const name of (await fsp.readdir(path.join(root, relative))).sort()) {
    const item = path.join(relative, name), info = await fsp.lstat(path.join(root, item));
    result.push([item, info.isDirectory() ? 'directory' : info.isSymbolicLink() ? await fsp.readlink(path.join(root, item)) : hash(await fsp.readFile(path.join(root, item)))]);
    if (info.isDirectory()) result.push(...await tree(root, item));
  }
  return result;
}

test('dry-run makes no writes, lock calls, build or remote mutations', async t => {
  const f = await fixture(t, {dirty: true, screenshotChanges: true});
  const original = await tree(f.root), result = await f.publish({dryRun: true, platform: 'linux', architecture: 'x64'});
  assert.equal(result.dryRun, true);
  assert.deepEqual(await tree(f.root), original);
  assert.ok(f.state.calls.every(call => call.command === 'git' && ['rev-parse', 'branch', 'remote', 'status'].includes(call.args[0])));
  assert.equal(f.state.events.includes('lock:acquire'), false);
  assert.match(f.state.logs.join('\n'), /pending changes/);
  assert.match(f.state.logs.join('\n'), /Screenshots: npm run screenshots before staging and committing source/);
  assert.equal(commandCalls(f.state, 'npm', ['run', 'screenshots']).length, 0);
  noGitPush(f.state); noReleaseMutation(f.state); noCleanup(f.state);
});

test('changing only package.json synchronizes release metadata before screenshots and commits it without dependency churn', async t => {
  const f = await fixture(t, {versionBumpOnly: true, staleMetadata: true, staleChangelog: true});
  const originalLock = JSON.parse(f.originalMetadata['package-lock.json']);
  const result = await f.publish();
  assert.equal(result.head, COMMITTED_HEAD);
  const prepared = f.state.metadataAtScreenshots, lock = JSON.parse(prepared['package-lock.json']);
  assert.equal(lock.version, VERSION);
  assert.equal(lock.packages[''].version, VERSION);
  assert.deepEqual(lock.packages['node_modules/fetchary'], originalLock.packages['node_modules/fetchary']);
  assert.match(prepared['Resources/Info.plist'], /<key>CFBundleShortVersionString<\/key>\s*<string>1\.2\.3<\/string>/);
  assert.match(prepared['Resources/Info.plist'], /<key>CFBundleVersion<\/key>\s*<string>1\.2\.3<\/string>/);
  assert.match(prepared['Resources/Info.plist'], /at\.oliverjessner\.cloutdock/);
  const changelog = prepared['docs/changelog.md'];
  assert.match(changelog, /^# 1\.2\.3\n\n- Update Fetchary to 3\.2\.1\n- Preserve sessions during refresh/);
  assert.equal(changelog.endsWith(f.previousChangelog), true, 'historical notes remain byte-for-byte unchanged');
  assert.doesNotMatch(f.state.releaseNotes, /Previous release/);
  assert.match(f.state.releaseNotes, /Update Fetchary to 3\.2\.1/);
  assert.deepEqual(f.state.committedMetadata, prepared, 'the synchronized files belong to the tested release commit');
  for (const name of ['package.json', ...Object.keys(prepared)]) assert.ok(f.state.committedPending.includes(name));
  before(f.state, 'git commit', 'npm test');
  before(f.state, 'npm test', 'npm run dist:mac');
  before(f.state, 'npm run dist:mac', `git push origin ${COMMITTED_HEAD}:refs/heads/main`);
});

test('version-only dry-run previews metadata synchronization and generated notes without writing or publishing', async t => {
  const f = await fixture(t, {versionBumpOnly: true, staleMetadata: true, staleChangelog: true});
  const original = await tree(f.root), result = await f.publish({dryRun: true, platform: 'linux'});
  assert.equal(result.dryRun, true);
  assert.deepEqual(await tree(f.root), original);
  const output = f.state.logs.join('\n');
  for (const name of ['package-lock.json', 'Resources/Info.plist', 'docs/changelog.md']) assert.ok(output.includes(name));
  assert.match(output, /Update Fetchary to 3\.2\.1/);
  assert.doesNotMatch(result.plan.notes, /Previous release/);
  assert.ok(f.state.calls.every(call => call.command === 'git' && ['rev-parse', 'branch', 'remote', 'status', 'merge-base', 'log'].includes(call.args[0])));
  assert.equal(f.state.events.includes('lock:acquire'), false);
  noGitPush(f.state); noReleaseMutation(f.state); noCleanup(f.state);
});

test('authentication, tap and existing-release preflight failures leave unsynchronized metadata untouched', async t => {
  const scenarios = [
    {name: 'GitHub authentication', settings: {failCommand: (command, args) => command === 'gh' && args[0] === 'auth'}, error: /injected/},
    {name: 'tap preflight', settings: {failTapPreflight: true}, error: /injected/},
    {name: 'existing release', settings: {existingRelease: 'draft'}, error: /already exists/},
  ];
  for (const scenario of scenarios) await t.test(scenario.name, async st => {
    const f = await fixture(st, {versionBumpOnly: true, staleMetadata: true, staleChangelog: true, ...scenario.settings});
    const original = await tree(f.root);
    await assert.rejects(f.publish(), scenario.error);
    assert.deepEqual(await tree(f.root), original);
    assert.equal(commandCalls(f.state, 'npm', ['run', 'screenshots']).length, 0);
    assert.equal(commandCalls(f.state, 'git', ['commit']).length, 0);
    noGitPush(f.state); noReleaseMutation(f.state); noCleanup(f.state);
  });
});

test('resume rejects stale committed version metadata without rewriting the original release commit', async t => {
  const f = await fixture(t, {existingRelease: 'draft', staleMetadata: true});
  const original = await tree(f.root);
  await assert.rejects(f.publish({resume: true}), /--resume requires synchronized release metadata/);
  assert.deepEqual(await tree(f.root), original);
  assert.equal(f.state.head, INITIAL_HEAD);
  assert.equal(commandCalls(f.state, 'npm', []).length, 0);
  assert.equal(commandCalls(f.state, 'git', ['commit']).length, 0);
  noGitPush(f.state); noReleaseMutation(f.state); noCleanup(f.state);
});

test('artifact recovery skips version synchronization and preserves stale source metadata', async t => {
  const f = await fixture(t, {existingRelease: 'published', dirty: true, staleMetadata: true});
  const original = await tree(f.root);
  const result = await f.publish({resume: true, resumeArtifacts: true});
  assert.equal(result.recoveredArtifacts, true);
  assert.deepEqual(await tree(f.root), original);
  assert.equal(f.state.head, INITIAL_HEAD);
  assert.equal(f.state.events.includes('brew:publish'), true);
  noSourcePreparation(f.state); noReleaseMutation(f.state); noCleanup(f.state);
});

test('dirty main is committed, tested and built before push; exact commit is tagged and verified before Brew and cleanup', async t => {
  const f = await fixture(t, {dirty: true, screenshotChanges: true}), result = await f.publish();
  assert.equal(result.head, COMMITTED_HEAD);
  assert.equal(f.state.tagCommit, COMMITTED_HEAD);
  assert.equal(JSON.parse(await fsp.readFile(path.join(f.releaseDirectory, 'manifest.json'), 'utf8')).sourceCommit, COMMITTED_HEAD);
  before(f.state, 'lock:acquire', 'npm run screenshots');
  before(f.state, 'brew:preflight', 'npm run screenshots');
  before(f.state, `gh api --hostname github.com --paginate --slurp repos/${REPO}/releases?per_page=100`, 'npm run screenshots');
  before(f.state, 'npm run screenshots', 'git add -A');
  before(f.state, 'git add -A', 'git commit -m publish v1.2.3');
  before(f.state, 'git commit -m publish v1.2.3', 'npm test');
  assert.equal(commandCalls(f.state, 'npm', ['run', 'screenshots']).length, 1);
  assert.equal(commandCalls(f.state, 'npm', ['run', 'screenshots'])[0].options.inherit, true);
  assert.equal(f.state.committedScreenshot.toString(), 'fresh screenshot fixture');
  assert.match(f.state.committedPending, /README\.md/);
  assert.match(f.state.committedPending, /docs\/screenshots\/overview\.png/);
  before(f.state, 'npm test', 'xcrun swift test');
  before(f.state, 'xcrun swift test', 'npm run dist:mac');
  before(f.state, 'npm run dist:mac', `git push origin ${COMMITTED_HEAD}:refs/heads/main`);
  before(f.state, `git push origin ${COMMITTED_HEAD}:refs/heads/main`, 'git tag -a v1.2.3');
  before(f.state, 'git rev-parse v1.2.3^{commit}', `git push origin ${f.state.tagObject}:refs/tags/v1.2.3`);
  before(f.state, 'gh release create', 'gh release upload');
  before(f.state, 'gh release edit', 'brew:publish');
  before(f.state, 'brew:publish', 'cleanup');
  assert.equal(commandCalls(f.state, 'gh', ['release', 'upload']).length, 3);
  assert.equal(f.state.release.assets.length, 3);
  assert.equal(f.state.release.draft, false);
  assert.equal(f.state.events.at(-1), 'lock:release');
});

test('new screenshots alone create the release commit before tests, build and publication', async t => {
  const f = await fixture(t, {screenshotChanges: true});
  assert.equal(f.state.pending, '');
  const result = await f.publish();
  assert.equal(result.head, COMMITTED_HEAD);
  assert.equal(commandCalls(f.state, 'git', ['commit']).length, 1);
  assert.equal(f.state.committedScreenshot.toString(), 'fresh screenshot fixture');
  assert.equal(f.state.committedPending, ' M docs/screenshots/overview.png');
  assert.equal(JSON.parse(await fsp.readFile(path.join(f.releaseDirectory, 'manifest.json'), 'utf8')).sourceCommit, COMMITTED_HEAD);
  before(f.state, 'npm run screenshots', 'git add -A');
  before(f.state, 'git commit', 'npm test');
});

test('screenshot failures preserve pending work and artifacts before staging, commits or release side effects', async t => {
  const scenarios = [
    {name: 'capture command failure', settings: {failCommand: (command, args) => command === 'npm' && args.join(' ') === 'run screenshots'}},
    {name: 'partial capture failure', settings: {screenshotFailureAfterWrite: true}},
  ];
  for (const scenario of scenarios) await t.test(scenario.name, async st => {
    const f = await fixture(st, {dirty: true, ...scenario.settings});
    const originalArtifacts = await tree(f.releaseDirectory);
    await assert.rejects(f.publish(), /npm run screenshots failed: injected/);
    assert.equal(f.state.head, INITIAL_HEAD); assert.equal(f.state.tagCommit, null);
    assert.match(f.state.pending, /README\.md/);
    for (const prefix of [['add'], ['commit'], ['tag']]) assert.equal(commandCalls(f.state, 'git', prefix).length, 0);
    assert.equal(commandCalls(f.state, 'npm', ['test']).length, 0);
    assert.equal(commandCalls(f.state, 'npm', ['run', 'dist:mac']).length, 0);
    assert.equal(commandCalls(f.state, 'xcrun', ['swift', 'test']).length, 0);
    assert.equal(f.state.events.includes('brew:publish'), false);
    noGitPush(f.state); noReleaseMutation(f.state); noCleanup(f.state);
    assert.deepEqual(await tree(f.releaseDirectory), originalArtifacts);
    assert.equal(f.state.events.at(-1), 'lock:release');
  });
});

test('the publish CLI refuses npm registry lifecycle invocation before even a local dry-run plan', async t => {
  const f = await fixture(t), original = await tree(f.root);
  const result = spawnSync(process.execPath, [path.join(__dirname, '../publish.cjs'), '--dry-run'],
    {cwd: f.root, env: {...process.env, npm_command: 'publish'}, encoding: 'utf8', timeout: 10_000});
  assert.equal(result.status, 1); assert.equal(result.stdout, '');
  assert.match(result.stderr, /Use npm run publish/);
  assert.match(result.stderr, /including --dry-run/);
  assert.deepEqual(await tree(f.root), original);
});

test('preflight, tests/build, upload and tap failures retain local artifacts and skip cleanup', async t => {
  const scenarios = [
    {name: 'GitHub authentication', settings: {failCommand: (command, args) => command === 'gh' && args[0] === 'auth'}, noPush: true},
    {name: 'tap preflight', settings: {failTapPreflight: true}, noPush: true},
    {name: 'Node tests', settings: {failCommand: (command, args) => command === 'npm' && args[0] === 'test'}, noPush: true},
    {name: 'Swift tests', settings: {failCommand: (command, args) => command === 'xcrun' && args[0] === 'swift'}, noPush: true},
    {name: 'build', settings: {failCommand: (command, args) => command === 'npm' && args.join(' ') === 'run dist:mac'}, noPush: true},
    {name: 'upload', settings: {failCommand: (command, args) => command === 'gh' && args[1] === 'upload'}},
    {name: 'Homebrew', settings: {failTap: true}},
  ];
  for (const scenario of scenarios) await t.test(scenario.name, async st => {
    const f = await fixture(st, scenario.settings);
    await assert.rejects(f.publish(), /injected/);
    noCleanup(f.state);
    if (scenario.noPush) { noGitPush(f.state); noReleaseMutation(f.state); }
    assert.ok(fs.existsSync(path.join(f.releaseDirectory, ASSET)));
    assert.ok(fs.existsSync(path.join(f.releaseDirectory, 'SHA256SUMS')));
    assert.ok(fs.existsSync(path.join(f.releaseDirectory, 'manifest.json')));
    if (scenario.name === 'Homebrew') assert.equal(f.state.release.draft, false);
    if (scenario.name === 'upload') assert.equal(f.state.release.draft, true);
    assert.equal(f.state.events.at(-1), 'lock:release');
    if (['GitHub authentication', 'tap preflight'].includes(scenario.name)) {
      assert.equal(commandCalls(f.state, 'npm', ['run', 'screenshots']).length, 0);
    }
  });
});

test('a same-commit resume reuses existing assets without duplicate uploads, tags or commits', async t => {
  for (const existingRelease of ['draft', 'published']) await t.test(existingRelease, async st => {
    const f = await fixture(st, {existingRelease, screenshotChanges: true}), result = await f.publish({resume: true});
    assert.equal(result.head, INITIAL_HEAD);
    for (const prefix of [['commit'], ['tag']]) assert.equal(commandCalls(f.state, 'git', prefix).length, 0);
    assert.equal(commandCalls(f.state, 'npm', ['run', 'screenshots']).length, 0);
    assert.equal(await fsp.readFile(f.screenshotFile, 'utf8'), 'previous screenshot fixture');
    for (const action of ['create', 'upload']) assert.equal(commandCalls(f.state, 'gh', ['release', action]).length, 0);
    assert.equal(f.state.release.assets.length, 3);
    assert.equal(f.state.events.includes('brew:publish'), true);
    assert.equal(f.state.events.includes('cleanup'), true);
    assert.equal(commandCalls(f.state, 'gh', ['release', 'edit']).length, existingRelease === 'draft' ? 1 : 0);
  });
});

test('resume dry-run describes screenshot reuse without invoking a capture or changing the checkout', async t => {
  const f = await fixture(t, {existingRelease: 'draft', screenshotChanges: true}), original = await tree(f.root);
  await f.publish({resume: true, dryRun: true, platform: 'linux'});
  assert.match(f.state.logs.join('\n'), /Screenshots: skipped \(--resume preserves the release commit\)/);
  assert.deepEqual(await tree(f.root), original);
  assert.equal(commandCalls(f.state, 'npm', []).length, 0);
  assert.equal(f.state.events.includes('lock:acquire'), false);
});

test('resume fills only a missing draft asset and never repairs a published release by overwriting it', async t => {
  const draft = await fixture(t, {existingRelease: 'draft'});
  draft.state.release.assets = draft.state.release.assets.filter(asset => asset.name !== 'SHA256SUMS');
  await draft.publish({resume: true});
  const uploads = commandCalls(draft.state, 'gh', ['release', 'upload']);
  assert.equal(uploads.length, 1);
  assert.equal(path.basename(uploads[0].args[3]), 'SHA256SUMS');
  assert.equal(new Set(draft.state.release.assets.map(asset => asset.name)).size, 3);
  const published = await fixture(t, {existingRelease: 'published'});
  published.state.release.assets = published.state.release.assets.filter(asset => asset.name !== 'SHA256SUMS');
  await assert.rejects(published.publish({resume: true}), /published assets are never changed/);
  assert.equal(commandCalls(published.state, 'gh', ['release', 'upload']).length, 0);
  noCleanup(published.state);
});

test('wrong branch, extra origin destinations and a behind main fail before any publication', async t => {
  const settings = [{branch: 'feature'}, {origin: 'https://github.com/other/project.git'},
    {origin: `https://github.com/${REPO}.git\nhttps://github.com/other/project.git`}, {divergence: '0\t1'}];
  for (const configuration of settings) await t.test(JSON.stringify(configuration), async st => {
    const f = await fixture(st, configuration);
    await assert.rejects(f.publish(), /Check out main|origin must point only|behind or diverged/);
    noGitPush(f.state); noReleaseMutation(f.state); noCleanup(f.state);
    assert.equal(commandCalls(f.state, 'npm', ['test']).length, 0);
    assert.equal(commandCalls(f.state, 'npm', ['run', 'screenshots']).length, 0);
  });
});

test('resume refuses a dirty checkout or mismatched tag commit before tests, push or asset changes', async t => {
  for (const settings of [{existingRelease: 'draft', dirty: true}, {existingRelease: 'draft', tagCommit: OTHER_HEAD}]) await t.test(JSON.stringify(settings), async st => {
    const f = await fixture(st, settings);
    await assert.rejects(f.publish({resume: true}), /clean checkout|another commit/);
    assert.equal(commandCalls(f.state, 'npm', ['test']).length, 0);
    assert.equal(commandCalls(f.state, 'npm', ['run', 'screenshots']).length, 0);
    noGitPush(f.state); noReleaseMutation(f.state); noCleanup(f.state);
  });
});

test('existing releases need explicit resume, and changed tag identity is never pushed', async t => {
  const exists = await fixture(t, {existingRelease: 'draft'});
  await assert.rejects(exists.publish(), /already exists/);
  assert.equal(commandCalls(exists.state, 'npm', ['run', 'screenshots']).length, 0);
  noGitPush(exists.state); noReleaseMutation(exists.state); noCleanup(exists.state);
  const changed = await fixture(t, {tagChangesDuringPublish: true});
  await assert.rejects(changed.publish(), /tag changed/);
  assert.equal(commandCalls(changed.state, 'git', ['push', 'origin', `${changed.state.tagObject}:refs/tags/${TAG}`]).length, 0);
  noReleaseMutation(changed.state); noCleanup(changed.state);
});

test('manifest tampering and symlinked assets fail before push and remain available for inspection', async t => {
  for (const settings of [{tamperManifest: true}, ...[ASSET, 'SHA256SUMS', 'manifest.json'].map(symlinkAsset => ({symlinkAsset}))]) await t.test(JSON.stringify(settings), async st => {
    const f = await fixture(st, settings);
    await assert.rejects(f.publish(), /manifest must match|regular file/);
    noGitPush(f.state); noReleaseMutation(f.state); noCleanup(f.state);
    assert.ok(fs.existsSync(path.join(f.releaseDirectory, ASSET)));
    if (settings.symlinkAsset) assert.equal((await fsp.lstat(path.join(f.releaseDirectory, settings.symlinkAsset))).isSymbolicLink(), true);
  });
});

test('build-created tracked changes cannot be published', async t => {
  const f = await fixture(t, {dirtyAfterBuild: true});
  await assert.rejects(f.publish(), /Tests\/build changed/);
  noGitPush(f.state); noReleaseMutation(f.state); noCleanup(f.state);
});

test('draft publication waits for verified remote metadata; duplicate remote assets are rejected', async t => {
  const invalid = await fixture(t, {invalidUploadMetadata: true});
  await assert.rejects(invalid.publish(), /metadata does not match/);
  assert.equal(commandCalls(invalid.state, 'gh', ['release', 'edit']).length, 0);
  assert.equal(invalid.state.release.draft, true);
  noCleanup(invalid.state);
  const duplicate = await fixture(t, {existingRelease: 'draft'});
  duplicate.state.release.assets.push({...duplicate.state.release.assets[0]});
  await assert.rejects(duplicate.publish({resume: true}), /Expected one uploaded asset/);
  assert.equal(commandCalls(duplicate.state, 'gh', ['release', 'upload']).length, 0);
  assert.equal(commandCalls(duplicate.state, 'gh', ['release', 'edit']).length, 0);
  noCleanup(duplicate.state);
});

test('missing remote digests require downloaded bytes before and after draft publication', async t => {
  const f = await fixture(t, {missingDigest: true});
  await f.publish();
  assert.equal(commandCalls(f.state, 'gh', ['release', 'download']).length, 6);
  const edit = f.state.events.findIndex(event => event.startsWith('gh release edit'));
  assert.equal(f.state.events.slice(0, edit).filter(event => event.startsWith('gh release download')).length, 3);
  for (const directory of f.state.downloads) assert.equal(fs.existsSync(directory), false, 'temporary verification downloads are removed');
  assert.equal(f.state.events.includes('cleanup'), true);
});

test('a corrupt fallback download retains the draft and artifacts and prevents Brew/cleanup', async t => {
  const f = await fixture(t, {missingDigest: true, corruptDownload: true});
  await assert.rejects(f.publish(), /Downloaded asset checksum does not match/);
  assert.equal(f.state.release.draft, true);
  assert.equal(commandCalls(f.state, 'gh', ['release', 'edit']).length, 0);
  assert.equal(f.state.events.includes('brew:publish'), false);
  noCleanup(f.state);
  assert.ok(fs.existsSync(path.join(f.releaseDirectory, ASSET)));
  for (const directory of f.state.downloads) assert.equal(fs.existsSync(directory), false);
});

test('cleanup failure after successful GitHub and Homebrew publication is reported as retryable', async t => {
  const f = await fixture(t, {failCleanup: true}), result = await f.publish();
  assert.equal(result.release.draft, false);
  assert.equal(result.cleanup, undefined);
  assert.match(f.state.logs.join('\n'), /cleanup could not finish/);
  assert.match(f.state.logs.join('\n'), /npm run cleanup -- --apply/);
});

test('checkout changes during tap publication keep the just-published artifacts', async t => {
  const f = await fixture(t, {changedAfterTap: true});
  const result = await f.publish();
  assert.equal(result.release.draft, false);
  noCleanup(f.state);
  assert.ok(fs.existsSync(path.join(f.releaseDirectory, ASSET)));
  assert.match(f.state.logs.join('\n'), /checkout changed during publication/);
});

const releaseListCalls = state => commandCalls(state, 'gh', ['api']).filter(call => call.args.includes(`repos/${REPO}/releases?per_page=100`));
const noSourcePreparation = state => {
  noGitPush(state);
  for (const prefix of [['add'], ['commit'], ['tag']]) assert.equal(commandCalls(state, 'git', prefix).length, 0);
  assert.equal(commandCalls(state, 'npm', []).length, 0);
  assert.equal(commandCalls(state, 'xcrun', []).length, 0);
};

test('new drafts and each upload refresh use authenticated listings when tag lookup returns 404', async t => {
  const f = await fixture(t), result = await f.publish();
  assert.equal(result.release.draft, false);
  assert.equal(releaseListCalls(f.state).length, 5, 'initial absence, created draft and three asset refreshes require listings');
  assert.equal(commandCalls(f.state, 'gh', ['release', 'upload']).length, 3);
  assert.equal(commandCalls(f.state, 'gh', ['release', 'edit']).length, 1);
  assert.ok(f.state.assetsBeforePublication.every(asset => asset.browser_download_url === assetURL(asset.name, true)), 'draft uploads use GitHub temporary untagged URLs');
  assert.ok(result.release.assets.every(asset => asset.browser_download_url === assetURL(asset.name)), 'published assets use their version-tag URLs');
});

test('a newly created draft may appear late without repeating creation or delaying preflight', async t => {
  const f = await fixture(t, {metadataDelays: {create: 2}});
  const result = await f.publish();
  assert.equal(result.release.draft, false);
  assert.equal(f.state.metadataReads.preflight, 1);
  assert.equal(f.state.metadataReads.create, 3);
  assert.deepEqual(f.state.waits, [1000, 2000]);
  before(f.state, 'gh release create', 'wait:1000');
  before(f.state, 'wait:2000', 'gh release upload');
  assert.equal(commandCalls(f.state, 'gh', ['release', 'create']).length, 1);
  assert.equal(commandCalls(f.state, 'gh', ['release', 'upload']).length, 3);
  assert.equal(f.state.events.includes('brew:publish'), true);
});

test('a draft that never becomes visible exhausts bounded reads while preserving artifacts', async t => {
  const f = await fixture(t, {metadataDelays: {create: Infinity}});
  const originalArtifacts = await tree(f.releaseDirectory);
  await assert.rejects(f.publish(), /The draft release could not be found/);
  assert.equal(f.state.metadataReads.preflight, 1);
  assert.equal(f.state.metadataReads.create, 5);
  assert.deepEqual(f.state.waits, [1000, 2000, 4000, 8000]);
  assert.equal(commandCalls(f.state, 'gh', ['release', 'create']).length, 1);
  assert.equal(commandCalls(f.state, 'gh', ['release', 'upload']).length, 0);
  assert.equal(commandCalls(f.state, 'gh', ['release', 'edit']).length, 0);
  assert.equal(f.state.events.includes('brew:publish'), false);
  noCleanup(f.state);
  assert.deepEqual(await tree(f.releaseDirectory), originalArtifacts);
  assert.equal(f.state.events.at(-1), 'lock:release');
});

test('post-create authentication failures and malformed metadata fail immediately without retries', async t => {
  const scenarios = [
    {name: 'tag authentication failure', settings: {metadataTagErrors: {create: 'HTTP 403: Forbidden'}}, error: /Could not inspect GitHub release v1\.2\.3.*403/},
    {name: 'listing request failure', settings: {metadataListErrors: {create: 'HTTP 503: Unavailable'}}, error: /Could not inspect GitHub release list.*503/},
    {name: 'malformed tag JSON', settings: {metadataTagBodies: {create: '{'}}, error: /invalid release metadata/},
    {name: 'malformed release listing', settings: {metadataListBodies: {create: '{}'}}, error: /invalid release-list metadata/},
  ];
  for (const scenario of scenarios) await t.test(scenario.name, async st => {
    const f = await fixture(st, scenario.settings);
    await assert.rejects(f.publish(), scenario.error);
    assert.equal(f.state.metadataReads.create, 1);
    assert.deepEqual(f.state.waits, []);
    assert.equal(commandCalls(f.state, 'gh', ['release', 'create']).length, 1);
    assert.equal(commandCalls(f.state, 'gh', ['release', 'upload']).length, 0);
    assert.equal(commandCalls(f.state, 'gh', ['release', 'edit']).length, 0);
    assert.equal(f.state.events.includes('brew:publish'), false);
    noCleanup(f.state);
    assert.ok(fs.existsSync(path.join(f.releaseDirectory, ASSET)));
  });
});

test('stale asset lists are reread without uploading any release asset twice', async t => {
  const names = [ASSET, 'SHA256SUMS', 'manifest.json'];
  const f = await fixture(t, {metadataDelays: Object.fromEntries(names.map(name => [`upload:${name}`, 2]))});
  const result = await f.publish();
  assert.equal(result.release.draft, false);
  assert.deepEqual(commandCalls(f.state, 'gh', ['release', 'upload']).map(call => path.basename(call.args[3])), names);
  assert.deepEqual(f.state.waits, [1000, 2000, 1000, 2000, 1000, 2000]);
  for (const name of names) assert.equal(f.state.metadataReads[`upload:${name}`], 3);
  assert.equal(new Set(result.release.assets.map(asset => asset.name)).size, 3);
  assert.equal(commandCalls(f.state, 'gh', ['release', 'edit']).length, 1);
  assert.equal(f.state.events.includes('brew:publish'), true);
});

test('publishing waits for the draft flag to disappear without repeating the release edit', async t => {
  const f = await fixture(t, {metadataDelays: {edit: 2}});
  const result = await f.publish();
  assert.equal(result.release.draft, false);
  assert.equal(f.state.metadataReads.edit, 3);
  assert.deepEqual(f.state.waits, [1000, 2000]);
  assert.equal(commandCalls(f.state, 'gh', ['release', 'edit']).length, 1);
  before(f.state, 'gh release edit', 'wait:1000');
  before(f.state, 'wait:2000', 'brew:publish');
  assert.ok(result.release.assets.every(asset => asset.browser_download_url === assetURL(asset.name)));
});

test('metadata that stays stale after an upload or publication never permits Homebrew or cleanup', async t => {
  for (const phase of [`upload:${ASSET}`, 'edit']) await t.test(phase, async st => {
    const f = await fixture(st, {metadataDelays: {[phase]: Infinity}});
    const originalArtifacts = await tree(f.releaseDirectory);
    await assert.rejects(f.publish(), phase === 'edit'
      ? /GitHub has not published the verified release/ : /The uploaded release asset could not be found/);
    assert.equal(f.state.metadataReads[phase], 5);
    assert.deepEqual(f.state.waits, [1000, 2000, 4000, 8000]);
    assert.equal(commandCalls(f.state, 'gh', ['release', 'upload']).length, phase === 'edit' ? 3 : 1);
    assert.equal(commandCalls(f.state, 'gh', ['release', 'edit']).length, phase === 'edit' ? 1 : 0);
    assert.equal(f.state.events.includes('brew:publish'), false);
    noCleanup(f.state);
    assert.deepEqual(await tree(f.releaseDirectory), originalArtifacts);
  });
});

test('an existing draft on a later page resumes by exact tag while unrelated tags are ignored', async t => {
  const f = await fixture(t, {existingRelease: 'draft'});
  f.state.listPages = release => [[{tag_name: `${TAG}-other`}, {tag_name: 'v9.9.9'}], [release]];
  await f.publish({resume: true});
  assert.equal(releaseListCalls(f.state).length, 1);
  assert.equal(commandCalls(f.state, 'gh', ['release', 'create']).length, 0);
  assert.equal(commandCalls(f.state, 'gh', ['release', 'edit']).length, 1);
});

test('published releases use tag metadata without a listing fallback', async t => {
  const f = await fixture(t, {existingRelease: 'published'});
  await f.publish({resume: true});
  assert.equal(releaseListCalls(f.state).length, 0);
});

test('release lookup never hides a non-404 tag failure behind a draft listing', async t => {
  const f = await fixture(t, {tagAPIError: 'HTTP 403: Forbidden'});
  await assert.rejects(f.publish(), /Could not inspect GitHub release v1\.2\.3.*403/);
  assert.equal(releaseListCalls(f.state).length, 0);
  noGitPush(f.state); noReleaseMutation(f.state); noCleanup(f.state);
});

test('ambiguous draft tags, invalid listing responses and invalid release metadata stop publication', async t => {
  const cases = [
    {name: 'duplicate exact tags across pages', configure: state => { state.listPages = release => [[release], [{...release}]]; }, error: /Multiple GitHub releases match/},
    {name: 'listing request failure', configure: state => { state.listAPIError = 'HTTP 503: Unavailable'; }, error: /Could not inspect GitHub release list/},
    {name: 'invalid listing JSON', configure: state => { state.listAPIBody = '{'; }, error: /invalid release-list metadata/},
    {name: 'non-paginated listing object', configure: state => { state.listAPIBody = '{}'; }, error: /invalid release-list metadata/},
    {name: 'malformed listing record', configure: state => { state.listAPIBody = '[[null]]'; }, error: /invalid release-list metadata/},
    {name: 'prerelease draft', configure: state => { state.release.prerelease = true; }, error: /Unexpected release version/},
    {name: 'invalid draft flag', configure: state => { state.release.draft = 'true'; }, error: /Unexpected release version/},
    {name: 'invalid asset list', configure: state => { state.release.assets = null; }, error: /Unexpected release version/},
    {name: 'wrong published tag', configure: state => { state.tagAPIBody = JSON.stringify({...state.release, tag_name: 'v9.9.9'}); }, error: /Unexpected release version/},
  ];
  for (const scenario of cases) await t.test(scenario.name, async st => {
    const f = await fixture(st, {existingRelease: 'draft'});
    scenario.configure(f.state);
    await assert.rejects(f.publish({resume: true}), scenario.error);
    noGitPush(f.state); noReleaseMutation(f.state); noCleanup(f.state);
    assert.equal(commandCalls(f.state, 'npm', ['test']).length, 0);
  });
});

test('artifact recovery requires explicit resume and its dry-run performs no new checkout reads or mutations', async t => {
  const invalid = await fixture(t);
  await assert.rejects(invalid.publish({resumeArtifacts: true}), /--resume-artifacts requires --resume/);
  assert.equal(invalid.state.calls.length, 0);
  const preview = await fixture(t, {dirty: true});
  await preview.publish({resume: true, resumeArtifacts: true, dryRun: true, platform: 'linux'});
  assert.match(preview.state.logs.join('\n'), /artifact recovery/);
  assert.ok(preview.state.calls.every(call => call.command === 'git' && ['rev-parse', 'branch', 'remote', 'status'].includes(call.args[0])));
  assert.equal(preview.state.events.includes('lock:acquire'), false);
  noSourcePreparation(preview.state); noReleaseMutation(preview.state); noCleanup(preview.state);
});

test('artifact recovery publishes preserved tagged artifacts while retaining edited newer source', async t => {
  const f = await fixture(t, {existingRelease: 'draft', dirty: true, screenshotChanges: true, head: OTHER_HEAD, tagCommit: INITIAL_HEAD,
    artifactHead: INITIAL_HEAD, trackedDiff: 'existing local source edits', indexDiff: 'existing staged edits'});
  f.state.release.assets = [];
  const originalArtifacts = await tree(f.releaseDirectory);
  const result = await f.publish({resume: true, resumeArtifacts: true});
  assert.equal(result.recoveredArtifacts, true);
  assert.equal(result.head, INITIAL_HEAD);
  assert.equal(result.release.draft, false);
  assert.equal(f.state.head, OTHER_HEAD);
  assert.equal(f.state.pending, ' M README.md');
  assert.equal(f.state.tagCommit, INITIAL_HEAD);
  assert.equal(await fsp.readFile(f.screenshotFile, 'utf8'), 'previous screenshot fixture');
  assert.deepEqual(await tree(f.releaseDirectory), originalArtifacts);
  assert.equal(commandCalls(f.state, 'gh', ['release', 'create']).length, 0);
  assert.equal(commandCalls(f.state, 'gh', ['release', 'upload']).length, 3);
  assert.equal(commandCalls(f.state, 'gh', ['release', 'edit']).length, 1);
  assert.equal(f.state.events.includes('brew:publish'), true);
  noSourcePreparation(f.state); noCleanup(f.state);
});

test('artifact recovery of a published release verifies existing assets without release mutations', async t => {
  const f = await fixture(t, {existingRelease: 'published', dirty: true});
  const result = await f.publish({resume: true, resumeArtifacts: true});
  assert.equal(result.recoveredArtifacts, true);
  assert.equal(f.state.events.includes('brew:publish'), true);
  noSourcePreparation(f.state); noReleaseMutation(f.state); noCleanup(f.state);
});

test('artifact recovery requires both an existing fetched tag and an existing release', async t => {
  for (const missing of ['tag', 'release']) await t.test(missing, async st => {
    const f = await fixture(st, {existingRelease: 'draft', dirty: true});
    if (missing === 'tag') f.state.tagCommit = null;
    else f.state.release = null;
    await assert.rejects(f.publish({resume: true, resumeArtifacts: true}), /requires the existing fetched release tag|requires an existing GitHub draft or published release/);
    noSourcePreparation(f.state); noReleaseMutation(f.state); noCleanup(f.state);
  });
});

test('artifact recovery rejects a manifest from another commit without rebuilding or changing the release', async t => {
  const f = await fixture(t, {existingRelease: 'draft', dirty: true});
  artifacts(f.root, OTHER_HEAD);
  await assert.rejects(f.publish({resume: true, resumeArtifacts: true}), /manifest must match/);
  noSourcePreparation(f.state); noReleaseMutation(f.state); noCleanup(f.state);
  assert.ok(fs.existsSync(path.join(f.releaseDirectory, ASSET)));
});

test('artifact recovery requires the matching tag on origin and accepts an existing lightweight tag', async t => {
  for (const settings of [{remoteTagMissing: true}, {remoteTagCommit: OTHER_HEAD}]) await t.test(JSON.stringify(settings), async st => {
    const f = await fixture(st, {existingRelease: 'draft', dirty: true, ...settings});
    f.state.release.assets = [];
    await assert.rejects(f.publish({resume: true, resumeArtifacts: true}), /remote release tag must already match/);
    noSourcePreparation(f.state); noReleaseMutation(f.state); noCleanup(f.state);
  });
  const lightweight = await fixture(t, {existingRelease: 'published', dirty: true, remoteLightweightTag: true});
  const result = await lightweight.publish({resume: true, resumeArtifacts: true});
  assert.equal(result.recoveredArtifacts, true);
  noSourcePreparation(lightweight.state); noReleaseMutation(lightweight.state); noCleanup(lightweight.state);
});

test('checkout or tag changes during artifact verification stop recovery before uploads', async t => {
  for (const change of ['changedRecoverySnapshot', 'changedRecoveryIndex', 'changedRecoveryUntracked', 'changedRecoveryTag']) await t.test(change, async st => {
    const f = await fixture(st, {existingRelease: 'draft', dirty: true, [change]: true, trackedDiff: 'original tracked edits',
      indexDiff: 'original staged edits', ...(change === 'changedRecoveryUntracked' ? {untrackedNames: ['new-source.txt']} : {})});
    if (change === 'changedRecoveryUntracked') await fsp.writeFile(path.join(f.root, 'new-source.txt'), 'original untracked edits');
    f.state.release.assets = [];
    await assert.rejects(f.publish({resume: true, resumeArtifacts: true}), /checkout changed during artifact recovery|release tag changed during artifact recovery/);
    noSourcePreparation(f.state); noReleaseMutation(f.state); noCleanup(f.state);
    assert.ok(fs.existsSync(path.join(f.releaseDirectory, ASSET)));
  });
});

test('artifact recovery rechecks source edits before subsequent uploads and never publishes an incomplete draft', async t => {
  const f = await fixture(t, {existingRelease: 'draft', dirty: true, changedCheckoutAfterUpload: true});
  f.state.release.assets = [];
  await assert.rejects(f.publish({resume: true, resumeArtifacts: true}), /checkout changed during artifact recovery/);
  assert.equal(commandCalls(f.state, 'gh', ['release', 'upload']).length, 1);
  assert.equal(commandCalls(f.state, 'gh', ['release', 'edit']).length, 0);
  assert.equal(f.state.release.draft, true);
  noSourcePreparation(f.state); noCleanup(f.state);
});

test('artifact recovery reuses an already uploaded DMG with a GitHub temporary draft URL', async t => {
  const f = await fixture(t, {existingRelease: 'draft', dirty: true});
  f.state.release.assets = f.state.release.assets.filter(asset => asset.name === ASSET);
  assert.equal(f.state.release.assets[0].browser_download_url, assetURL(ASSET, true));
  const result = await f.publish({resume: true, resumeArtifacts: true});
  const uploads = commandCalls(f.state, 'gh', ['release', 'upload']);
  assert.equal(result.recoveredArtifacts, true);
  assert.equal(result.release.draft, false);
  assert.deepEqual(uploads.map(call => path.basename(call.args[3])), ['SHA256SUMS', 'manifest.json']);
  assert.equal(new Set(result.release.assets.map(asset => asset.name)).size, 3);
  assert.ok(result.release.assets.every(asset => asset.browser_download_url === assetURL(asset.name)));
  noSourcePreparation(f.state); noCleanup(f.state);
});

test('draft assets accept only exact GitHub repository URLs and still require uploaded size and digest', async t => {
  const bytes = Buffer.from('draft URL verification fixture');
  const expected = {name: ASSET, size: bytes.length, sha256: hash(bytes)};
  const valid = assetRecord(ASSET, bytes, false, true);
  const plan = {root: '/unused-draft-verification-fixture', tag: TAG};
  const noDownload = () => assert.fail('an available digest must be checked without downloading');
  await verifyRemoteAsset(plan, {draft: true, assets: [valid]}, expected, noDownload);
  await verifyRemoteAsset(plan, {draft: true, assets: [{...valid, browser_download_url: assetURL(ASSET)}]}, expected, noDownload);

  const invalidURLs = [
    assetURL(ASSET, true).replace('https:', 'http:'),
    assetURL(ASSET, true).replace('github.com', 'github.com.evil.example'),
    assetURL(ASSET, true).replace('github.com', 'github.com@evil.example'),
    assetURL(ASSET, true).replace('github.com', 'github.com:443'),
    assetURL(ASSET, true).replace(REPO, 'other/CloutDock'),
    assetURL(ASSET, true).replace(REPO, `${REPO}-other`),
    assetURL(ASSET, true).replace(DRAFT_TAG, 'untagged-'),
    assetURL(ASSET, true).replace(DRAFT_TAG, 'untagged-not-a-hex-token'),
    assetURL(ASSET, true).replace(DRAFT_TAG, 'v9.9.9'),
    assetURL('different.dmg', true),
    `${assetURL(ASSET, true)}?download=1`,
    `${assetURL(ASSET, true)}#fragment`,
    `${assetURL(ASSET, true)}/`,
    `${assetURL(ASSET, true)}\n`,
  ];
  for (const browser_download_url of invalidURLs) await t.test(browser_download_url, async () => {
    await assert.rejects(verifyRemoteAsset(plan, {draft: true, assets: [{...valid, browser_download_url}]}, expected, noDownload), /metadata does not match/);
  });
  for (const [name, change, error] of [
    ['wrong state', {state: 'starter'}, /metadata does not match/],
    ['wrong size', {size: bytes.length + 1}, /metadata does not match/],
    ['wrong digest', {digest: `sha256:${'0'.repeat(64)}`}, /checksum does not match/],
  ]) await t.test(name, async () => {
    await assert.rejects(verifyRemoteAsset(plan, {draft: true, assets: [{...valid, ...change}]}, expected, noDownload), error);
  });
});

test('temporary draft asset URLs are rejected once the release is published', async () => {
  const bytes = Buffer.from('published URL verification fixture');
  const expected = {name: ASSET, size: bytes.length, sha256: hash(bytes)};
  const asset = assetRecord(ASSET, bytes, false, true);
  const noDownload = () => assert.fail('invalid URLs must fail before downloading');
  for (const draft of [false, 'true', undefined]) {
    await assert.rejects(verifyRemoteAsset({root: '/unused-published-verification-fixture', tag: TAG}, {draft, assets: [asset]}, expected, noDownload), /metadata does not match/);
  }
});

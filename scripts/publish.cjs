#!/usr/bin/env node
'use strict';

const {spawnSync} = require('node:child_process');
const {createHash} = require('node:crypto');
const {createReadStream, realpathSync, existsSync} = require('node:fs');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const {setTimeout: delay} = require('node:timers/promises');
const {parseArgs} = require('node:util');
const {planVersionSync, applyVersionSync} = require('./release-metadata.cjs');
const projectDirectory = path.resolve(__dirname, '..');
const repository = 'oliverjessner/CloutDock';
const stableVersion = /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/;

function commandRunner(command, args, options = {}) {
  const result = spawnSync(command, args, {
    cwd: options.cwd, encoding: 'utf8', shell: false,
    env: {...process.env, ...options.env}, stdio: options.inherit ? 'inherit' : 'pipe',
    maxBuffer: 8 * 1024 * 1024, timeout: options.timeout,
  });
  if (result.error) throw new Error(`Could not run ${command}: ${result.error.message}`, {cause: result.error});
  return {...result, stdout: result.stdout || '', stderr: result.stderr || ''};
}
function checked(run, root, command, args, options = {}) {
  const result = run(command, args, {cwd: root, ...options});
  if (result.status !== 0) throw new Error(`${command} ${args.join(' ')} failed: ${result.stderr.trim() || result.stdout.trim() || result.signal || result.status}`);
  return options.rawOutput ? result.stdout : result.stdout.trim();
}

async function releasePlan(root = projectDirectory, {tapDirectory, prepareMetadata = false, run = commandRunner} = {}) {
  root = realpathSync(root);
  const pkg = JSON.parse(await fs.readFile(path.join(root, 'package.json'), 'utf8'));
  if (pkg.name !== 'cloutdock' || !stableVersion.test(pkg.version)) throw new Error('package.json must name cloutdock and have a stable X.Y.Z version.');
  let notes, versionSync;
  if (prepareMetadata) {
    versionSync = await planVersionSync(root, {run});
    if (versionSync.version !== pkg.version) throw new Error('package.json changed while preparing release metadata.');
    notes = versionSync.notes;
  } else {
    const changelog = await fs.readFile(path.join(root, 'docs/changelog.md'), 'utf8');
    const sections = changelog.split(/^#[ \t]+/m);
    const first = (sections[1] || '').split(/\r?\n/);
    const title = first.shift()?.trim().replace(/^v/, '');
    const body = first.join('\n').trim();
    if (title !== pkg.version || !body) throw new Error('The first changelog section must match package.json.version and contain release notes.');
    notes = `# ${pkg.version}\n\n${body}\n`;
  }
  const tag = `v${pkg.version}`, assetName = `CloutDock-${pkg.version}-arm64.dmg`;
  return {root, version: pkg.version, tag, repository, branch: 'main', remote: 'origin', assetName,
    releaseDirectory: path.join(root, 'dist/releases', tag),
    tapDirectory: path.resolve(root, tapDirectory || process.env.HOMEBREW_TAP_DIR || '../homebrew-tap'),
    notes, ...(versionSync ? {versionSync} : {})};
}

function inspectCheckout(plan, run = commandRunner) {
  const git = args => checked(run, plan.root, 'git', args);
  if (realpathSync(git(['rev-parse', '--show-toplevel'])) !== plan.root) throw new Error('Run publish from the CloutDock Git checkout.');
  if (git(['branch', '--show-current']) !== 'main') throw new Error('Check out main before publishing.');
  const remotes = new Set([`https://github.com/${repository}`, `git@github.com:${repository}`, `ssh://git@github.com/${repository}`]);
  for (const args of [['remote', 'get-url', '--all', 'origin'], ['remote', 'get-url', '--push', '--all', 'origin']]) {
    const urls = git(args).split('\n').map(value => value.replace(/\/$/, '').replace(/\.git$/, ''));
    if (urls.length !== 1 || !remotes.has(urls[0])) throw new Error(`The origin must point only to ${repository}.`);
  }
  return {head: git(['rev-parse', 'HEAD']), pending: git(['status', '--porcelain'])};
}

async function checkoutSnapshot(plan, run) {
  const checkout = inspectCheckout(plan, run);
  const git = args => checked(run, plan.root, 'git', args, {rawOutput: true});
  const hash = createHash('sha256');
  hash.update(JSON.stringify([checkout, git(['diff', '--binary', '--no-ext-diff', '--no-textconv', 'HEAD']),
    git(['diff', '--cached', '--binary', '--no-ext-diff', '--no-textconv', 'HEAD'])]));
  const untracked = git(['ls-files', '--others', '--exclude-standard', '-z']).split('\0').filter(Boolean).sort();
  for (const name of untracked) {
    const file = path.resolve(plan.root, name);
    if (!file.startsWith(`${plan.root}${path.sep}`)) throw new Error('Untracked checkout path is outside this project.');
    const info = await fs.lstat(file);
    if (!info.isFile() && !info.isSymbolicLink()) throw new Error('Cannot snapshot an unexpected untracked checkout path.');
    hash.update(JSON.stringify([name, info.mode, info.isSymbolicLink() ? await fs.readlink(file) : await sha256(file)]));
  }
  const after = inspectCheckout(plan, run);
  if (checkout.head !== after.head || checkout.pending !== after.pending) throw new Error('The checkout changed while recording artifact recovery state.');
  return hash.digest('hex');
}

function githubRelease(plan, run) {
  const result = run('gh', ['api', '--hostname', 'github.com', `repos/${repository}/releases/tags/${plan.tag}`], {cwd: plan.root, timeout: 60_000});
  let release;
  if (result.status !== 0) {
    if (!/HTTP 404|\(404\)/.test(result.stderr)) throw new Error(`Could not inspect GitHub release ${plan.tag}: ${result.stderr.trim() || result.status}`);
    // The tag endpoint only returns published releases. Authenticated listings
    // also include drafts, including the one just created by this publisher.
    const listed = run('gh', ['api', '--hostname', 'github.com', '--paginate', '--slurp', `repos/${repository}/releases?per_page=100`], {cwd: plan.root, timeout: 60_000});
    if (listed.status !== 0) throw new Error(`Could not inspect GitHub release list: ${listed.stderr.trim() || listed.status}`);
    let pages;
    try { pages = JSON.parse(listed.stdout); } catch (error) { throw new Error('GitHub returned invalid release-list metadata.', {cause: error}); }
    if (!Array.isArray(pages) || pages.some(page => !Array.isArray(page)
        || page.some(item => !item || typeof item !== 'object' || typeof item.tag_name !== 'string'))) throw new Error('GitHub returned invalid release-list metadata.');
    const matches = pages.flat().filter(item => item.tag_name === plan.tag);
    if (matches.length > 1) throw new Error(`Multiple GitHub releases match ${plan.tag}; refusing to choose a draft.`);
    if (!matches.length) return null;
    [release] = matches;
  } else {
    try { release = JSON.parse(result.stdout); } catch (error) { throw new Error('GitHub returned invalid release metadata.', {cause: error}); }
  }
  if (!release || typeof release !== 'object' || release.tag_name !== plan.tag || release.prerelease !== false
      || typeof release.draft !== 'boolean' || !Array.isArray(release.assets)) throw new Error('Unexpected release version, prerelease state or asset metadata.');
  return release;
}
async function refreshedGithubRelease(plan, run, {wait, log, failure, ready = () => true}) {
  // GitHub can acknowledge a mutation before tag/list reads expose it. Only
  // retry missing or stale metadata; request and validation errors still fail.
  const delays = [1000, 2000, 4000, 8000];
  for (let attempt = 0; ; attempt += 1) {
    const release = githubRelease(plan, run);
    if (release && ready(release)) return release;
    if (attempt === delays.length) throw new Error(failure);
    log(`Waiting for updated GitHub release metadata for ${plan.tag} (${attempt + 1}/${delays.length})...`);
    await wait(delays[attempt]);
  }
}
async function sha256(file) {
  const hash = createHash('sha256');
  for await (const chunk of createReadStream(file)) hash.update(chunk);
  return hash.digest('hex');
}
async function loadArtifacts(plan, head) {
  const directory = await fs.lstat(plan.releaseDirectory);
  if (!directory.isDirectory() || directory.isSymbolicLink() || await fs.realpath(plan.releaseDirectory) !== plan.releaseDirectory) throw new Error('Release output must be a regular directory inside this checkout.');
  const artifacts = [];
  for (const name of [plan.assetName, 'SHA256SUMS', 'manifest.json']) {
    const file = path.join(plan.releaseDirectory, name), info = await fs.lstat(file);
    if (!info.isFile() || info.isSymbolicLink() || !info.size) throw new Error(`Release asset must be a non-empty regular file: ${name}`);
    artifacts.push({name, file, size: info.size, sha256: await sha256(file)});
  }
  const manifest = JSON.parse(await fs.readFile(artifacts[2].file, 'utf8'));
  if (manifest.version !== plan.version || manifest.tag !== plan.tag || manifest.architecture !== 'arm64'
      || manifest.asset !== plan.assetName || manifest.sha256 !== artifacts[0].sha256 || manifest.sourceCommit !== head) throw new Error('The release manifest must match this version, ARM64 DMG, checksum and source commit.');
  if ((await fs.readFile(artifacts[1].file, 'utf8')).trim() !== `${artifacts[0].sha256}  ${plan.assetName}`) throw new Error('SHA256SUMS does not match the DMG.');
  return artifacts;
}
async function verifyRemoteAsset(plan, release, expected, run = commandRunner) {
  const assets = (release.assets || []).filter(item => item.name === expected.name);
  if (assets.length !== 1) throw new Error(`Expected one uploaded asset named ${expected.name}.`);
  const asset = assets[0];
  const downloadPrefix = `https://github.com/${repository}/releases/download/`;
  const expectedURL = `${downloadPrefix}${plan.tag}/${expected.name}`;
  // GitHub uses an untagged placeholder in draft asset URLs even when the
  // release already names an existing tag. Published assets must use that tag.
  const draftPath = typeof asset.browser_download_url === 'string' && asset.browser_download_url.startsWith(downloadPrefix)
    ? asset.browser_download_url.slice(downloadPrefix.length).split('/') : [];
  const draftURL = release.draft === true && draftPath.length === 2
    && /^untagged-[a-f0-9]+$/.test(draftPath[0]) && draftPath[1] === expected.name;
  const validURL = asset.browser_download_url === expectedURL || draftURL;
  if (asset.state !== 'uploaded' || asset.size !== expected.size || !validURL) throw new Error(`Uploaded asset metadata does not match: ${expected.name}`);
  if (asset.digest) {
    if (asset.digest !== `sha256:${expected.sha256}`) throw new Error(`Uploaded asset checksum does not match: ${expected.name}`);
    return;
  }
  const temporary = await fs.mkdtemp(path.join(os.tmpdir(), 'cloutdock-release-verify-'));
  try {
    checked(run, plan.root, 'gh', ['release', 'download', plan.tag, '--repo', repository, '--pattern', expected.name, '--dir', temporary]);
    const downloaded = path.join(temporary, expected.name), info = await fs.lstat(downloaded);
    if (!info.isFile() || info.isSymbolicLink() || info.size !== expected.size || await sha256(downloaded) !== expected.sha256) throw new Error(`Downloaded asset checksum does not match: ${expected.name}`);
  } finally { await fs.rm(temporary, {recursive: true, force: true}); }
}

function printPlan(plan, checkout, log, {resume = false, resumeArtifacts = false} = {}) {
  if (resumeArtifacts) {
    log(`CloutDock ${plan.tag} artifact recovery\nCheckout: ${checkout.head} (source will not be published)\nAssets: ${plan.releaseDirectory}/{${plan.assetName},SHA256SUMS,manifest.json}\nGitHub: require the existing tag and release; verify preserved artifacts, upload missing draft assets, then publish\nHomebrew: ${plan.tapDirectory}/Casks/cloutdock.rb + README.md, scoped commit and push\nScreenshots, tests, build, source commits/pushes, tag changes and cleanup: skipped\n`);
    return;
  }
  const screenshots = resume ? 'skipped (--resume preserves the release commit)' : 'npm run screenshots before staging and committing source';
  const metadata = resume ? 'reuse the synchronized release commit'
    : plan.versionSync.changes.map(change => change.path).join(', ') || 'already synchronized';
  const commit = resume ? `${checkout.head} (reuse the clean release commit)`
    : `publish ${plan.tag} if pending changes or generated screenshots differ; otherwise ${checkout.head}`;
  log(`CloutDock ${plan.tag} on main\nVersion sync: ${metadata}\nScreenshots: ${screenshots}\nCommit: ${commit}\nTests: npm test; xcrun swift test\nBuild: npm run dist:mac\nAssets: ${plan.releaseDirectory}/{${plan.assetName},SHA256SUMS,manifest.json}\nGitHub: push main and ${plan.tag}, upload and verify assets in a draft, then publish\nHomebrew: ${plan.tapDirectory}/Casks/cloutdock.rb + README.md, scoped commit and push\nCleanup: generated caches after GitHub and Homebrew succeed\n\n${plan.notes}`);
}

async function publishRelease({root = projectDirectory, dryRun = false, resume = false, resumeArtifacts = false, tapDirectory,
  run = commandRunner, log = console.log, platform = process.platform, architecture = process.arch,
  brewModule, cleanupModule, wait = delay} = {}) {
  if (resumeArtifacts && !resume) throw new Error('--resume-artifacts requires --resume.');
  let plan = await releasePlan(root, {tapDirectory, prepareMetadata: !resume, run});
  let checkout = inspectCheckout(plan, run);
  if (dryRun) { printPlan(plan, checkout, log, {resume, resumeArtifacts}); return {plan, dryRun: true}; }
  if (platform !== 'darwin' || architecture !== 'arm64') throw new Error('Publishing currently requires Apple Silicon and macOS 14 or newer.');
  if (Number(process.versions.node.split('.')[0]) < 26) throw new Error('Node.js 26 or newer is required.');
  brewModule ||= require('./publish-brew.cjs');
  cleanupModule ||= require('./cleanup.cjs');
  return cleanupModule.withPublishLock(plan.root, {purpose: 'publish'}, async token => {
    const command = (name, args, options) => checked(run, plan.root, name, args, options);
    const git = args => command('git', args);
    const recoverySnapshot = resumeArtifacts ? await checkoutSnapshot(plan, run) : null;
    command('gh', ['auth', 'status', '--hostname', 'github.com']);
    command('brew', ['--version']);
    command('ruby', ['--version']);
    if (!resumeArtifacts) command('xcrun', ['--find', 'swift']);
    await brewModule.inspectLocalTap(plan.tapDirectory, {version: plan.version, allowPendingPublication: true});
    git(['fetch', '--tags', 'origin', 'main']);
    if (!resumeArtifacts && !/^\d+\s+0$/.test(git(['rev-list', '--left-right', '--count', 'HEAD...refs/remotes/origin/main']))) throw new Error('main is behind or diverged from origin/main; synchronize it before publishing.');
    const tagged = run('git', ['show-ref', '--verify', '--quiet', `refs/tags/${plan.tag}`], {cwd: plan.root});
    if (![0, 1].includes(tagged.status)) throw new Error('Could not inspect the release tag.');
    if (resumeArtifacts && tagged.status !== 0) throw new Error('--resume-artifacts requires the existing fetched release tag.');
    let release = githubRelease(plan, run);
    if (resumeArtifacts && !release) throw new Error('--resume-artifacts requires an existing GitHub draft or published release.');
    if (!resume && (tagged.status === 0 || release)) throw new Error(`${plan.tag} already exists. Use --resume to finish this exact release without overwriting assets.`);
    checkout = inspectCheckout(plan, run);
    if (resume && !resumeArtifacts) {
      if (checkout.pending) throw new Error('--resume requires a clean checkout at the original release commit.');
      if (tagged.status === 0 && git(['rev-parse', `${plan.tag}^{commit}`]) !== checkout.head) throw new Error('The release tag points to another commit.');
      if (release && tagged.status !== 0) throw new Error('A GitHub release exists without its fetched tag; refusing to guess its commit.');
      const metadata = await planVersionSync(plan.root, {run});
      if (metadata.changes.length) throw new Error('--resume requires synchronized release metadata at the original release commit.');
    } else if (!resumeArtifacts) {
      // Fetching tags can make the previous release available for generated
      // notes. Replan under the publish lock, after all remote preflight checks.
      const prepared = await releasePlan(plan.root, {tapDirectory: plan.tapDirectory, prepareMetadata: true, run});
      if (prepared.version !== plan.version) throw new Error('package.json changed during publication preflight; review and retry.');
      plan = prepared;
      await applyVersionSync(plan.root, plan.versionSync);
      if (plan.versionSync.changes.length) log(`Synchronized ${plan.version}: ${plan.versionSync.changes.map(change => change.path).join(', ')}`);
      command('npm', ['run', 'screenshots'], {inherit: true, env: {CLOUTDOCK_PUBLISH_LOCK_TOKEN: token}});
      git(['add', '-A']);
      const staged = run('git', ['diff', '--cached', '--quiet'], {cwd: plan.root});
      if (staged.status === 1) git(['commit', '-m', `publish ${plan.tag}`]);
      else if (staged.status !== 0) throw new Error('Could not inspect staged release changes.');
    }
    const head = git(['rev-parse', resumeArtifacts ? `${plan.tag}^{commit}` : 'HEAD']);
    if (resumeArtifacts) {
      log(`Recovering preserved ${plan.tag} artifacts from ${head}; current source will not be built or published.`);
    } else {
      const committedPlan = await releasePlan(plan.root, {tapDirectory: plan.tapDirectory});
      if (committedPlan.version !== plan.version || committedPlan.notes !== plan.notes) throw new Error('Release metadata changed during preparation; review and retry.');
      log(`Testing and packaging ${plan.tag} from ${head}`);
      command('npm', ['test'], {inherit: true});
      const env = {CLOUTDOCK_TEST_NODE: process.execPath};
      if (!process.env.DEVELOPER_DIR && existsSync('/Applications/Xcode.app/Contents/Developer')) env.DEVELOPER_DIR = '/Applications/Xcode.app/Contents/Developer';
      command('xcrun', ['swift', 'test'], {inherit: true, env});
      command('npm', ['run', 'dist:mac'], {inherit: true});
      if (git(['status', '--porcelain'])) throw new Error('Tests/build changed the working tree; review and commit those changes before publishing.');
      if (git(['rev-parse', 'HEAD']) !== head || git(['branch', '--show-current']) !== 'main') throw new Error('The checkout changed during the release build.');
    }
    const artifacts = await loadArtifacts(plan, head);
    let remoteRecoveryTagVerified = false;
    const verifyRecoveryState = async () => {
      if (!resumeArtifacts) return;
      if (await checkoutSnapshot(plan, run) !== recoverySnapshot) throw new Error('The checkout changed during artifact recovery; keeping all artifacts.');
      if (git(['rev-parse', `${plan.tag}^{commit}`]) !== head) throw new Error('The release tag changed during artifact recovery.');
      if (!remoteRecoveryTagVerified) {
        const tagRef = `refs/tags/${plan.tag}`, peeledRef = `${tagRef}^{}`;
        const refs = new Map();
        for (const line of git(['ls-remote', '--tags', 'origin', tagRef, peeledRef]).split('\n').filter(Boolean)) {
          const [sha, ref, extra] = line.split('\t');
          if (extra !== undefined || !/^[a-f0-9]{40}$/.test(sha) || ![tagRef, peeledRef].includes(ref) || refs.has(ref)) throw new Error('Unexpected remote release tag metadata.');
          refs.set(ref, sha);
        }
        if (!refs.has(tagRef) || (refs.get(peeledRef) || refs.get(tagRef)) !== head) throw new Error('The remote release tag must already match the preserved artifact commit.');
        remoteRecoveryTagVerified = true;
      }
    };
    const temporary = await fs.mkdtemp(path.join(os.tmpdir(), 'cloutdock-publish-'));
    try {
      const notes = path.join(temporary, 'release-notes.md');
      await fs.writeFile(notes, plan.notes, {mode: 0o600});
      if (resumeArtifacts) {
        await verifyRecoveryState();
      } else {
        const beforePush = inspectCheckout(plan, run);
        if (beforePush.head !== head || beforePush.pending) throw new Error('The checkout changed after packaging; review it before publishing.');
        git(['push', 'origin', `${head}:refs/heads/main`]);
        if (tagged.status !== 0) git(['tag', '-a', plan.tag, head, '-F', notes]);
        if (git(['rev-parse', `${plan.tag}^{commit}`]) !== head) throw new Error('The tag changed during publication.');
        const tagObject = git(['rev-parse', `refs/tags/${plan.tag}`]);
        git(['push', 'origin', `${tagObject}:refs/tags/${plan.tag}`]);
      }
      if (!release) {
        command('gh', ['release', 'create', plan.tag, '--repo', repository, '--verify-tag', '--draft', '--title', plan.tag, '--notes-file', notes]);
        release = await refreshedGithubRelease(plan, run, {wait, log, failure: 'The draft release could not be found.'});
      }
      for (const expected of artifacts) {
        if (!(release.assets || []).some(item => item.name === expected.name)) {
          if (!release.draft) throw new Error(`Published release is missing ${expected.name}; published assets are never changed.`);
          await verifyRecoveryState();
          command('gh', ['release', 'upload', plan.tag, expected.file, '--repo', repository]);
          release = await refreshedGithubRelease(plan, run, {wait, log, failure: 'The uploaded release asset could not be found.',
            ready: current => current.assets.some(item => item.name === expected.name)});
        }
        await verifyRemoteAsset(plan, release, expected, run);
      }
      if (release.draft) {
        await verifyRecoveryState();
        command('gh', ['release', 'edit', plan.tag, '--repo', repository, '--draft=false', '--latest']);
      }
      release = await refreshedGithubRelease(plan, run, {wait, log, failure: 'GitHub has not published the verified release.',
        ready: current => !current.draft});
      for (const expected of artifacts) await verifyRemoteAsset(plan, release, expected, run);
      log(`GitHub release published: https://github.com/${repository}/releases/tag/${plan.tag}`);
      try { await brewModule.publishBrew({root: plan.root, version: plan.version, tapDirectory: plan.tapDirectory}); }
      catch (error) { throw new Error(`GitHub release is ready, but Homebrew failed. Retry with npm run publish:brew. ${error.message}`, {cause: error}); }
      if (resumeArtifacts) {
        log(`Recovered ${plan.tag}: brew install --cask oliverjessner/tap/cloutdock\nArtifact recovery skips cleanup and preserves the current checkout and release files.`);
        return {plan, head, release, recoveredArtifacts: true};
      }
      let cleanup;
      try {
        const finalCheckout = inspectCheckout(plan, run);
        const finalPlan = await releasePlan(plan.root, {tapDirectory: plan.tapDirectory});
        if (finalCheckout.head !== head || finalCheckout.pending || finalPlan.version !== plan.version) throw new Error('The checkout changed during publication; keeping generated artifacts.');
        cleanup = await cleanupModule.cleanup({root: plan.root, apply: true, publishLockToken: token});
      }
      catch (error) { log(`Release and Homebrew succeeded; cleanup could not finish: ${error.message}\nRetry: npm run cleanup -- --apply`); }
      log(`Published ${plan.tag}: brew install --cask oliverjessner/tap/cloutdock`);
      return {plan, head, release, cleanup};
    } finally { await fs.rm(temporary, {recursive: true, force: true}); }
  });
}

async function main() {
  if (process.env.npm_command === 'publish') throw new Error('Use npm run publish for the CloutDock GitHub/Homebrew release. npm publish, including --dry-run, is not supported.');
  const {values} = parseArgs({options: {'dry-run': {type: 'boolean'}, resume: {type: 'boolean'}, 'resume-artifacts': {type: 'boolean'}, help: {type: 'boolean', short: 'h'}}});
  if (values.help) {
    console.log(`Usage: npm run publish -- [--dry-run] [--resume [--resume-artifacts]]

Change only version in package.json for a new release. After preflight the
publisher synchronizes package-lock.json and both macOS bundle version fields.
It keeps matching release notes, promotes Unreleased notes, or creates a new
changelog section from commits since the previous release tag. If no commit
notes are available it uses a neutral release entry; historical notes are kept.

Generate README screenshots, commit pending changes on main, test/build an ARM64
DMG, push main and its tag, upload verified assets to GitHub, publish the Homebrew
cask in ../homebrew-tap, then clean generated output. Screenshots run after
synchronization and before the source commit; capture failure stops publication.
--dry-run previews synchronization and release notes without writing files.
--resume finishes the same clean, synchronized release commit without changing
metadata, regenerating screenshots or replacing published assets.

--resume --resume-artifacts recovers an existing release from preserved DMG,
checksums and manifest matching its existing tag commit. Current source may
be edited or newer: no metadata synchronization, screenshots, build, tests,
source commit/push, tag change or cleanup is performed. The checkout must
remain unchanged during recovery.

Requires macOS 14+, Apple Silicon, Node 26+, authenticated gh and Homebrew.
Normal publishing also requires Xcode with XCTest. HOMEBREW_TAP_DIR overrides
../homebrew-tap. Homebrew-only retry: npm run publish:brew
Cleanup preview: npm run cleanup
`);
    return;
  }
  await publishRelease({dryRun: Boolean(values['dry-run']), resume: Boolean(values.resume), resumeArtifacts: Boolean(values['resume-artifacts'])});
}
if (require.main === module) main().catch(error => { console.error(`Publish failed: ${error.message}\nFailed publication keeps local artifacts. Use --resume with the same clean version and commit,\nor --resume --resume-artifacts to recover preserved files matching the existing release tag.`); process.exitCode = 1; });
module.exports = {releasePlan, inspectCheckout, loadArtifacts, verifyRemoteAsset, publishRelease, commandRunner, sha256};

#!/usr/bin/env node
'use strict';

const {spawnSync} = require('node:child_process');
const {createHash} = require('node:crypto');
const {createReadStream, realpathSync, existsSync} = require('node:fs');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const {parseArgs} = require('node:util');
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
  return result.stdout.trim();
}

async function releasePlan(root = projectDirectory, {tapDirectory} = {}) {
  root = realpathSync(root);
  const pkg = JSON.parse(await fs.readFile(path.join(root, 'package.json'), 'utf8'));
  if (pkg.name !== 'cloutdock' || !stableVersion.test(pkg.version)) throw new Error('package.json must name cloutdock and have a stable X.Y.Z version.');
  const changelog = await fs.readFile(path.join(root, 'docs/changelog.md'), 'utf8');
  const sections = changelog.split(/^#[ \t]+/m);
  const first = (sections[1] || '').split(/\r?\n/);
  const title = first.shift()?.trim().replace(/^v/, '');
  const body = first.join('\n').trim();
  if (title !== pkg.version || !body) throw new Error('The first changelog section must match package.json.version and contain release notes.');
  const tag = `v${pkg.version}`, assetName = `CloutDock-${pkg.version}-arm64.dmg`;
  return {root, version: pkg.version, tag, repository, branch: 'main', remote: 'origin', assetName,
    releaseDirectory: path.join(root, 'dist/releases', tag),
    tapDirectory: path.resolve(root, tapDirectory || process.env.HOMEBREW_TAP_DIR || '../homebrew-tap'),
    notes: `# ${pkg.version}\n\n${body}\n`};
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

function githubRelease(plan, run) {
  const result = run('gh', ['api', '--hostname', 'github.com', `repos/${repository}/releases/tags/${plan.tag}`], {cwd: plan.root, timeout: 60_000});
  if (result.status !== 0) {
    if (/HTTP 404|\(404\)/.test(result.stderr)) return null;
    throw new Error(`Could not inspect GitHub release ${plan.tag}: ${result.stderr.trim() || result.status}`);
  }
  let release;
  try { release = JSON.parse(result.stdout); } catch (error) { throw new Error('GitHub returned invalid release metadata.', {cause: error}); }
  if (release.tag_name !== plan.tag || release.prerelease || typeof release.draft !== 'boolean') throw new Error('Unexpected release version or prerelease state.');
  return release;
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
  const expectedURL = `https://github.com/${repository}/releases/download/${plan.tag}/${expected.name}`;
  if (asset.state !== 'uploaded' || asset.size !== expected.size || asset.browser_download_url !== expectedURL) throw new Error(`Uploaded asset metadata does not match: ${expected.name}`);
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

function printPlan(plan, checkout, log) {
  log(`CloutDock ${plan.tag} on main\nCommit: ${checkout.pending ? `publish ${plan.tag} (pending changes)` : checkout.head}\nTests: npm test; xcrun swift test\nBuild: npm run dist:mac\nAssets: ${plan.releaseDirectory}/{${plan.assetName},SHA256SUMS,manifest.json}\nGitHub: push main and ${plan.tag}, upload and verify assets in a draft, then publish\nHomebrew: ${plan.tapDirectory}/Casks/cloutdock.rb + README.md, scoped commit and push\nCleanup: generated caches after GitHub and Homebrew succeed\n\n${plan.notes}`);
}

async function publishRelease({root = projectDirectory, dryRun = false, resume = false, tapDirectory,
  run = commandRunner, log = console.log, platform = process.platform, architecture = process.arch,
  brewModule, cleanupModule} = {}) {
  const plan = await releasePlan(root, {tapDirectory});
  let checkout = inspectCheckout(plan, run);
  if (dryRun) { printPlan(plan, checkout, log); return {plan, dryRun: true}; }
  if (platform !== 'darwin' || architecture !== 'arm64') throw new Error('Publishing currently requires Apple Silicon and macOS 14 or newer.');
  if (Number(process.versions.node.split('.')[0]) < 26) throw new Error('Node.js 26 or newer is required.');
  brewModule ||= require('./publish-brew.cjs');
  cleanupModule ||= require('./cleanup.cjs');
  return cleanupModule.withPublishLock(plan.root, {purpose: 'publish'}, async token => {
    const command = (name, args, options) => checked(run, plan.root, name, args, options);
    const git = args => command('git', args);
    command('gh', ['auth', 'status', '--hostname', 'github.com']);
    command('brew', ['--version']);
    command('ruby', ['--version']);
    command('xcrun', ['--find', 'swift']);
    await brewModule.inspectLocalTap(plan.tapDirectory, {version: plan.version, allowPendingPublication: true});
    git(['fetch', '--tags', 'origin', 'main']);
    if (!/^\d+\s+0$/.test(git(['rev-list', '--left-right', '--count', 'HEAD...refs/remotes/origin/main']))) throw new Error('main is behind or diverged from origin/main; synchronize it before publishing.');
    const tagged = run('git', ['show-ref', '--verify', '--quiet', `refs/tags/${plan.tag}`], {cwd: plan.root});
    if (![0, 1].includes(tagged.status)) throw new Error('Could not inspect the release tag.');
    let release = githubRelease(plan, run);
    if (!resume && (tagged.status === 0 || release)) throw new Error(`${plan.tag} already exists. Use --resume to finish this exact release without overwriting assets.`);
    checkout = inspectCheckout(plan, run);
    if (resume) {
      if (checkout.pending) throw new Error('--resume requires a clean checkout at the original release commit.');
      if (tagged.status === 0 && git(['rev-parse', `${plan.tag}^{commit}`]) !== checkout.head) throw new Error('The release tag points to another commit.');
      if (release && tagged.status !== 0) throw new Error('A GitHub release exists without its fetched tag; refusing to guess its commit.');
    } else {
      git(['add', '-A']);
      const staged = run('git', ['diff', '--cached', '--quiet'], {cwd: plan.root});
      if (staged.status === 1) git(['commit', '-m', `publish ${plan.tag}`]);
      else if (staged.status !== 0) throw new Error('Could not inspect staged release changes.');
    }
    const head = git(['rev-parse', 'HEAD']);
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
    const artifacts = await loadArtifacts(plan, head);
    const temporary = await fs.mkdtemp(path.join(os.tmpdir(), 'cloutdock-publish-'));
    try {
      const notes = path.join(temporary, 'release-notes.md');
      await fs.writeFile(notes, plan.notes, {mode: 0o600});
      const beforePush = inspectCheckout(plan, run);
      if (beforePush.head !== head || beforePush.pending) throw new Error('The checkout changed after packaging; review it before publishing.');
      git(['push', 'origin', `${head}:refs/heads/main`]);
      if (tagged.status !== 0) git(['tag', '-a', plan.tag, head, '-F', notes]);
      if (git(['rev-parse', `${plan.tag}^{commit}`]) !== head) throw new Error('The tag changed during publication.');
      const tagObject = git(['rev-parse', `refs/tags/${plan.tag}`]);
      git(['push', 'origin', `${tagObject}:refs/tags/${plan.tag}`]);
      if (!release) {
        command('gh', ['release', 'create', plan.tag, '--repo', repository, '--verify-tag', '--draft', '--title', plan.tag, '--notes-file', notes]);
        release = githubRelease(plan, run);
      }
      if (!release) throw new Error('The draft release could not be found.');
      for (const expected of artifacts) {
        if (!(release.assets || []).some(item => item.name === expected.name)) {
          if (!release.draft) throw new Error(`Published release is missing ${expected.name}; published assets are never changed.`);
          command('gh', ['release', 'upload', plan.tag, expected.file, '--repo', repository]);
          release = githubRelease(plan, run);
          if (!release) throw new Error('The release disappeared during upload.');
        }
        await verifyRemoteAsset(plan, release, expected, run);
      }
      if (release.draft) command('gh', ['release', 'edit', plan.tag, '--repo', repository, '--draft=false', '--latest']);
      release = githubRelease(plan, run);
      if (!release || release.draft) throw new Error('GitHub has not published the verified release.');
      for (const expected of artifacts) await verifyRemoteAsset(plan, release, expected, run);
      log(`GitHub release published: https://github.com/${repository}/releases/tag/${plan.tag}`);
      try { await brewModule.publishBrew({root: plan.root, version: plan.version, tapDirectory: plan.tapDirectory}); }
      catch (error) { throw new Error(`GitHub release is ready, but Homebrew failed. Retry with npm run publish:brew. ${error.message}`, {cause: error}); }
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
  const {values} = parseArgs({options: {'dry-run': {type: 'boolean'}, resume: {type: 'boolean'}, help: {type: 'boolean', short: 'h'}}});
  if (values.help) {
    console.log(`Usage: npm run publish -- [--dry-run] [--resume]\n\nCommit pending changes on main, test/build an ARM64 DMG, push main and its tag,\nupload verified assets to GitHub, publish the Homebrew cask in ../homebrew-tap,\nthen clean generated output. --dry-run only prints the local plan; --resume\nfinishes the same clean, tagged commit without replacing published assets.\n\nRequires macOS 14+, Apple Silicon, Node 26+, Xcode with XCTest, authenticated gh\nand Homebrew. HOMEBREW_TAP_DIR overrides ../homebrew-tap.\nHomebrew-only retry: npm run publish:brew\nCleanup preview: npm run cleanup\n`);
    return;
  }
  await publishRelease({dryRun: Boolean(values['dry-run']), resume: Boolean(values.resume)});
}
if (require.main === module) main().catch(error => { console.error(`Publish failed: ${error.message}\nFailed publication keeps local artifacts. Use --resume only with the same version and commit.`); process.exitCode = 1; });
module.exports = {releasePlan, inspectCheckout, loadArtifacts, verifyRemoteAsset, publishRelease, commandRunner, sha256};

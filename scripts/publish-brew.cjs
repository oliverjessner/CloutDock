#!/usr/bin/env node
'use strict';

const { spawnSync } = require('node:child_process');
const { createHash } = require('node:crypto');
const { createReadStream, lstatSync, realpathSync } = require('node:fs');
const { lstat, mkdir, mkdtemp, open, readFile, rename, rm } = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const { parseArgs } = require('node:util');

const PROJECT = path.resolve(__dirname, '..');
const REPOSITORY = 'oliverjessner/CloutDock';
const TAP = 'oliverjessner/homebrew-tap';
const CASK = 'Casks/cloutdock.rb';
const FILES = [CASK, 'README.md'];
const DESCRIPTION = 'Social audience counts in your menu bar';

function versionOf(version) {
    if (typeof version !== 'string' || !/^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/.test(version)) {
        throw new Error(`Invalid stable version: ${version}`);
    }
    return version;
}

function run(command, args, { cwd = PROJECT, acceptedStatuses = [0] } = {}) {
    const result = spawnSync(command, args, {
        cwd, encoding: 'utf8', maxBuffer: 10 * 1024 * 1024,
        env: { ...process.env, HOMEBREW_NO_AUTO_UPDATE: '1' },
    });
    if (result.error) throw new Error(`Could not run ${command}: ${result.error.message}`);
    if (!acceptedStatuses.includes(result.status)) {
        throw new Error(`${command} ${args.join(' ')} failed: ${(result.stderr || result.stdout || result.signal || result.status).toString().trim()}`);
    }
    return result;
}

function regularFile(filename, { optional = false } = {}) {
    try {
        if (!lstatSync(filename).isFile()) throw new Error(`Expected a regular file, without symlinks: ${filename}`);
    } catch (error) {
        if (!(optional && error.code === 'ENOENT')) throw error;
    }
}

/** Read-only preflight, also used before the main release publisher pushes. */
function inspectLocalTap(tapDirectory, { version, allowPendingPublication = false } = {}) {
    const git = args => run('git', args, { cwd: tapDirectory }).stdout.trim();
    if (realpathSync(git(['rev-parse', '--show-toplevel'])) !== realpathSync(tapDirectory)) {
        throw new Error('The tap directory must be the root of its Git checkout.');
    }
    const valid = [`https://github.com/${TAP}`, `git@github.com:${TAP}`, `ssh://git@github.com/${TAP}`];
    for (const args of [['remote', 'get-url', '--all', 'origin'], ['remote', 'get-url', '--push', '--all', 'origin']]) {
        const remotes = git(args).split('\n').map(value => value.replace(/\/$/, '').replace(/\.git$/, ''));
        if (remotes.length !== 1 || !valid.includes(remotes[0])) throw new Error(`The tap origin must point only to ${TAP}.`);
    }
    if (git(['branch', '--show-current']) !== 'main') throw new Error("Check out the tap's main branch before publishing.");
    if (git(['status', '--porcelain=v1', '--untracked-files=all'])) throw new Error('The tap has uncommitted changes; preserve them before publishing.');
    regularFile(path.join(tapDirectory, 'README.md'));
    regularFile(path.join(tapDirectory, CASK), { optional: true });
    if (!lstatSync(path.join(tapDirectory, 'Casks')).isDirectory()) throw new Error('Casks must be a regular directory, without symlinks.');
    const counts = git(['rev-list', '--left-right', '--count', 'HEAD...refs/remotes/origin/main']);
    if (!/^\d+\s+\d+$/.test(counts)) throw new Error('Could not determine the tap branch state.');
    const [ahead, behind] = counts.split(/\s+/).map(Number);
    let pendingPublication = false;
    if (ahead) {
        const subject = git(['log', '-1', '--format=%s']);
        const changed = git(['diff', '--no-renames', '--name-only', 'refs/remotes/origin/main..HEAD']).split('\n').filter(Boolean);
        const parents = git(['rev-list', '--parents', '-n', '1', 'HEAD']).split(/\s+/);
        if (!allowPendingPublication || !version || ahead !== 1 || behind || parents.length !== 2
            || subject !== `Update CloutDock cask to v${versionOf(version)}`
            || changed.length === 0 || changed.some(file => !FILES.includes(file))) {
            throw new Error('The tap has unpublished or diverged commits; only the exact scoped CloutDock publication can be retried.');
        }
        pendingPublication = true;
    }
    return { head: git(['rev-parse', 'HEAD']), branch: 'main', ahead, behind, pendingPublication };
}

function downloadURL(version) {
    return `https://github.com/${REPOSITORY}/releases/download/v${version}/CloutDock-${version}-arm64.dmg`;
}

function selectReleaseAsset(release, version, tag = `v${version}`) {
    versionOf(version);
    if (tag !== `v${version}` || release?.tag_name !== tag || release.draft !== false || release.prerelease !== false
        || typeof release.published_at !== 'string' || !Number.isFinite(Date.parse(release.published_at))) {
        throw new Error(`Expected a published stable GitHub release for v${version}.`);
    }
    const name = `CloutDock-${version}-arm64.dmg`;
    const assets = (Array.isArray(release.assets) ? release.assets : []).filter(asset => asset.name === name);
    if (assets.length !== 1) throw new Error(`Expected exactly one ${name}, found ${assets.length}.`);
    const asset = assets[0];
    if (asset.browser_download_url !== downloadURL(version) || asset.state !== 'uploaded'
        || !Number.isSafeInteger(asset.size) || asset.size <= 0) {
        throw new Error('The DMG asset URL, upload state or size does not match the published CloutDock release.');
    }
    if (asset.digest != null && !/^sha256:[a-f0-9]{64}$/.test(asset.digest)) throw new Error('Invalid release asset SHA-256 digest.');
    return asset;
}

function renderCask({ version, sha256, url }) {
    versionOf(version);
    if (!/^[a-f0-9]{64}$/.test(sha256)) throw new Error('Invalid SHA-256 checksum.');
    if (url !== downloadURL(version)) throw new Error('The cask URL must be the exact CloutDock release DMG.');
    return `# frozen_string_literal: true

cask "cloutdock" do
  version "${version}"
  sha256 "${sha256}"

  url "https://github.com/${REPOSITORY}/releases/download/v#{version}/CloutDock-#{version}-arm64.dmg"
  name "CloutDock"
  desc "${DESCRIPTION}"
  homepage "https://github.com/${REPOSITORY}"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "CloutDock.app"

  uninstall quit: "at.oliverjessner.cloutdock"

  zap trash: [
    "~/Library/Application Support/CloutDock",
    "~/Library/Preferences/at.oliverjessner.cloutdock.plist",
  ]
end
`;
}

function updateTapReadme(readme) {
    const headings = [...readme.matchAll(/^## Installable Packages[ \t]*$/gm)];
    if (headings.length !== 1) throw new Error('Expected one Installable Packages section in the tap README.');
    const start = headings[0].index + headings[0][0].length;
    const next = /^## /m.exec(readme.slice(start));
    const end = next ? start + next.index : readme.length;
    let section = readme.slice(start, end);
    const rows = [...section.matchAll(/^\|.*\|[ \t]*$/gm)];
    if (rows.length < 2) throw new Error('Could not find the package table in the tap README.');
    const ownRows = [...section.matchAll(/^\|[ \t]*`cloutdock`[ \t]*\|.*$/gm)];
    if (ownRows.length > 1) throw new Error('Duplicate CloutDock table rows in the tap README.');
    const row = `| \`cloutdock\` | Cask | ${DESCRIPTION} | \`brew install --cask oliverjessner/tap/cloutdock\` |`;
    if (ownRows.length) section = section.replace(ownRows[0][0], row);
    else {
        const last = rows.at(-1), insertion = last.index + last[0].length;
        section = section.slice(0, insertion) + '\n' + row + section.slice(insertion);
    }
    const block = /```(?:sh|bash)\n([\s\S]*?)\n```/;
    if (!block.test(section)) throw new Error('Could not find the short-install code block in the tap README.');
    section = section.replace(block, (original, commands) => commands.split('\n').some(line => line.trim() === 'brew install --cask cloutdock')
        ? original : `\`\`\`sh\n${commands.trimEnd()}\nbrew install --cask cloutdock\n\`\`\``);
    let updated = readme.slice(0, start) + section + readme.slice(end);
    const caskSection = `## CloutDock Cask

Requires macOS 14 (Sonoma) or newer on Apple Silicon. Installs \`CloutDock.app\` with its bundled runtime; no separate Node.js installation is required.

\`\`\`sh
brew install --cask oliverjessner/tap/cloutdock
\`\`\`

Uninstalling preserves local accounts, measurements and sessions. The optional \`brew uninstall --zap --cask cloutdock\` also removes this app's local data and preferences.
`;
    const ownHeadings = [...updated.matchAll(/^## CloutDock Cask[ \t]*$/gm)];
    if (ownHeadings.length > 1) throw new Error('Duplicate CloutDock Cask sections in the tap README.');
    if (ownHeadings.length) {
        const ownStart = ownHeadings[0].index;
        const following = /^## /m.exec(updated.slice(ownStart + ownHeadings[0][0].length));
        const ownEnd = following ? ownStart + ownHeadings[0][0].length + following.index : updated.length;
        updated = updated.slice(0, ownStart) + caskSection + (ownEnd < updated.length ? '\n' + updated.slice(ownEnd) : '');
    } else updated = updated.trimEnd() + '\n\n' + caskSection;
    return updated;
}

async function optionalRead(filename) {
    try { return await readFile(filename, 'utf8'); }
    catch (error) { if (error.code === 'ENOENT') return null; throw error; }
}

async function atomicWrite(filename, content) {
    const temporary = path.join(path.dirname(filename), `.cloutdock-${process.pid}-${createHash('sha256').update(filename).digest('hex').slice(0, 10)}.tmp`);
    const mode = await lstat(filename).then(info => info.mode & 0o777).catch(error => {
        if (error.code === 'ENOENT') return 0o644;
        throw error;
    });
    let handle, created = false;
    try {
        handle = await open(temporary, 'wx', mode);
        created = true;
        await handle.writeFile(content);
        await handle.sync();
        await handle.close(); handle = null;
        await rename(temporary, filename);
    } finally {
        if (handle) await handle.close();
        if (created) await rm(temporary, { force: true });
    }
}

async function publishBrew({ root = PROJECT, version, dryRun = false, tapDirectory } = {}) {
    root = path.resolve(root);
    version = versionOf(version ?? JSON.parse(await readFile(path.join(root, 'package.json'), 'utf8')).version);
    const tag = `v${version}`;
    tapDirectory = path.resolve(root, tapDirectory ?? process.env.HOMEBREW_TAP_DIR ?? '../homebrew-tap');
    inspectLocalTap(tapDirectory, { version, allowPendingPublication: true });
    run('gh', ['auth', 'status', '-h', 'github.com'], { cwd: root });
    const release = JSON.parse(run('gh', ['api', '--method', 'GET', `repos/${REPOSITORY}/releases/tags/${tag}`], { cwd: root }).stdout);
    const asset = selectReleaseAsset(release, version);
    const tap = JSON.parse(run('gh', ['api', '--method', 'GET', `repos/${TAP}`], { cwd: root }).stdout);
    if (tap.default_branch !== 'main' || (!dryRun && tap.permissions?.push !== true)) throw new Error(`Push access to ${TAP} on main is required.`);
    run('brew', ['--version'], { cwd: root });
    const directory = await mkdtemp(path.join(os.tmpdir(), 'cloutdock-homebrew-'));
    // Share the established RSS publisher lock: both products edit this tap.
    const lockPath = path.join(os.tmpdir(), `rss-homebrew-${createHash('sha256').update(realpathSync(tapDirectory)).digest('hex')}.lock`);
    let lock;
    try {
        if (!dryRun) {
            lock = await open(lockPath, 'wx', 0o600).catch(error => {
                if (error.code === 'EEXIST') throw new Error(`Another publication is using this tap. If it has stopped, remove the stale lock: ${lockPath}`);
                throw error;
            });
            inspectLocalTap(tapDirectory, { version, allowPendingPublication: true });
            run('git', ['fetch', '--no-tags', 'origin', 'refs/heads/main:refs/remotes/origin/main'], { cwd: tapDirectory });
            const fetched = inspectLocalTap(tapDirectory, { version, allowPendingPublication: true });
            if (fetched.behind) run('git', ['merge', '--ff-only', 'refs/remotes/origin/main'], { cwd: tapDirectory });
        }
        const initial = inspectLocalTap(tapDirectory, { version, allowPendingPublication: true });
        const assetDirectory = path.join(directory, 'asset');
        await mkdir(assetDirectory);
        run('gh', ['release', 'download', tag, '--repo', REPOSITORY, '--pattern', asset.name, '--dir', assetDirectory], { cwd: root });
        const downloaded = path.join(assetDirectory, asset.name);
        const info = await lstat(downloaded);
        if (!info.isFile() || info.size !== asset.size || info.size === 0) throw new Error('Downloaded DMG size or file type does not match the release asset.');
        const hash = createHash('sha256');
        for await (const chunk of createReadStream(downloaded)) hash.update(chunk);
        const sha256 = hash.digest('hex');
        if (asset.digest != null && asset.digest !== `sha256:${sha256}`) throw new Error('Downloaded DMG SHA-256 does not match the GitHub release digest.');
        const cask = renderCask({ version, sha256, url: asset.browser_download_url });
        const caskFile = path.join(tapDirectory, CASK), readmeFile = path.join(tapDirectory, 'README.md');
        const originalCask = await optionalRead(caskFile), originalReadme = await readFile(readmeFile, 'utf8');
        const existingVersion = /^\s*version "(\d+\.\d+\.\d+)"[ \t]*$/m.exec(originalCask ?? '')?.[1];
        if (existingVersion) {
            const previous = existingVersion.split('.').map(BigInt), target = version.split('.').map(BigInt);
            const difference = previous.findIndex((part, index) => part !== target[index]);
            if (difference >= 0 && previous[difference] > target[difference]) throw new Error(`Refusing to downgrade the cask from ${existingVersion} to ${version}.`);
        }
        const readme = updateTapReadme(originalReadme);
        const preview = path.join(directory, CASK);
        await mkdir(path.dirname(preview));
        const previewHandle = await open(preview, 'wx', 0o600);
        try { await previewHandle.writeFile(cask); } finally { await previewHandle.close(); }
        run('ruby', ['-c', preview], { cwd: root });
        run('brew', ['style', preview], { cwd: root });
        if (await readFile(preview, 'utf8') !== cask) throw new Error('Validation unexpectedly modified the proposed cask.');
        if (initial.pendingPublication && (originalCask !== cask || originalReadme !== readme)) {
            throw new Error('The pending publication does not match this release; refusing an additional retry commit.');
        }
        if (dryRun) {
            console.log(`Dry run: ${tapDirectory} (main)\nSHA-256: ${sha256}\n\n${cask}`);
            console.log('No tap files, Git refs, commits or pushes changed.');
            return { dryRun: true, version, tag, sha256, cask, readme, tapDirectory };
        }
        const final = inspectLocalTap(tapDirectory, { version, allowPendingPublication: true });
        if (final.head !== initial.head || await optionalRead(caskFile) !== originalCask || await readFile(readmeFile, 'utf8') !== originalReadme) {
            throw new Error('The tap changed during publication. Retry from its new state.');
        }
        if (!initial.pendingPublication && (originalCask !== cask || originalReadme !== readme)) {
            // Both tool checks have passed before replacing either tap file.
            await atomicWrite(caskFile, cask);
            try { await atomicWrite(readmeFile, readme); }
            catch (error) {
                if (originalCask == null) await rm(caskFile, { force: true });
                else await atomicWrite(caskFile, originalCask);
                throw error;
            }
            const changed = run('git', ['diff', '--name-only'], { cwd: tapDirectory }).stdout.trim().split('\n').filter(Boolean);
            if (changed.some(file => !FILES.includes(file))) throw new Error('Unrelated tap files changed concurrently; no commit or push was performed.');
            run('git', ['add', '--', ...FILES], { cwd: tapDirectory });
            run('git', ['commit', '-m', `Update CloutDock cask to ${tag}`, '--', ...FILES], { cwd: tapDirectory });
            inspectLocalTap(tapDirectory, { version, allowPendingPublication: true });
        } else if (!initial.pendingPublication) {
            console.log(`Homebrew cask already up to date for ${tag}.`);
            return { dryRun: false, published: false, version, tag, sha256, cask, readme, tapDirectory, head: initial.head };
        }
        const publication = inspectLocalTap(tapDirectory, { version, allowPendingPublication: true });
        run('git', ['push', 'origin', `${publication.head}:refs/heads/main`], { cwd: tapDirectory });
        console.log(`Published ${tag}: brew install --cask oliverjessner/tap/cloutdock`);
        return { dryRun: false, published: true, version, tag, sha256, cask, readme, tapDirectory,
            head: publication.head };
    } finally {
        if (lock) { await lock.close(); await rm(lockPath, { force: true }); }
        await rm(directory, { recursive: true, force: true });
    }
}

async function main() {
    const { values } = parseArgs({ options: {
        version: { type: 'string' }, 'dry-run': { type: 'boolean' }, 'tap-path': { type: 'string' }, help: { type: 'boolean', short: 'h' },
    } });
    if (values.help) {
        console.log(`Usage: npm run publish:brew -- [--dry-run] [--version 0.1.0] [--tap-path ../homebrew-tap]

Verifies the published ARM64 DMG, checks the cask, then commits and pushes only
${CASK} and README.md in the local ${TAP} main checkout.
--dry-run performs read-only checks and prints the cask without changing the tap.
The version defaults to package.json. HOMEBREW_TAP_DIR can select the tap checkout.
Requires Node.js, git, authenticated gh, Ruby and Homebrew.`);
        return;
    }
    await publishBrew({ version: values.version, dryRun: Boolean(values['dry-run']), tapDirectory: values['tap-path'] });
}

module.exports = { publishBrew, inspectLocalTap, renderCask, updateTapReadme, selectReleaseAsset };
if (require.main === module) main().catch(error => { console.error(`Homebrew publish failed: ${error.message}`); process.exitCode = 1; });

#!/usr/bin/env node
'use strict';

const { execFileSync } = require('node:child_process');
const { createHash, randomUUID } = require('node:crypto');
const { createReadStream } = require('node:fs');
const { lstat, mkdir, readFile, readdir, realpath, rm, writeFile } = require('node:fs/promises');
const path = require('node:path');
const { parseArgs } = require('node:util');

const PROJECT = path.resolve(__dirname, '..');
const LOCK_NAME = '.cloutdock-publish.lock';
const REPOSITORY = 'oliverjessner/CloutDock';
const BUNDLE_ID = 'at.oliverjessner.cloutdock';
const VERSION = /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/;
const NODE_CACHE = /^node-v\d+\.\d+\.\d+-darwin-(?:arm64|x64)(\.tar\.gz(?:\.download)?)?$/;
const PREVIOUS_APP = /^CloutDock\.previous(?:\.\d{8}-\d{6})?\.app$/;
const RELEASE_DMG = /^CloutDock-((?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*))-(arm64|x64)\.dmg$/;
const generatedDirectories = Object.freeze(['.build', 'coverage', 'test-results', 'playwright-report']);

function isInside(parent, child) {
    const relative = path.relative(parent, child);
    return relative === '' || (!path.isAbsolute(relative) && relative !== '..' && !relative.startsWith(`..${path.sep}`));
}

function overlaps(left, right) { return isInside(left, right) || isInside(right, left); }

async function optionalStat(filename) {
    try { return await lstat(filename); } catch (error) { if (error.code === 'ENOENT') return null; throw error; }
}

async function inspectPath(root, relative) {
    const target = path.resolve(root, relative);
    if (target === root || !isInside(root, target)) throw new Error(`Path is outside the checkout: ${relative}`);
    let current = root;
    for (const component of path.relative(root, target).split(path.sep)) {
        current = path.join(current, component);
        const info = await optionalStat(current);
        if (!info) return null;
        if (info.isSymbolicLink()) throw new Error(`Symbolic link in generated path: ${relative}`);
        if (!isInside(root, await realpath(current))) throw new Error(`Path is outside the checkout: ${relative}`);
    }
    return lstat(target);
}

async function inspectProject(directory) {
    const root = await realpath(directory);
    const manifest = JSON.parse(await readFile(path.join(root, 'package.json'), 'utf8'));
    const swift = await readFile(path.join(root, 'Package.swift'), 'utf8');
    const plist = await readFile(path.join(root, 'Resources/Info.plist'), 'utf8');
    if (manifest.name !== 'cloutdock' || !/name:\s*"CloutDock"/.test(swift)
        || !plist.includes(`<string>${BUNDLE_ID}</string>`)) throw new Error('Cleanup requires the CloutDock project root');
    const checkout = execFileSync('git', ['rev-parse', '--show-toplevel'], { cwd: root, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim();
    if (await realpath(checkout) !== root) throw new Error('Cleanup requires the root of the Git checkout');
    return { root, manifest };
}

async function inspectPublishLock(root) {
    const info = await inspectPath(root, LOCK_NAME);
    if (!info) return null;
    if (!info.isDirectory()) throw new Error('Publish lock must be a directory');
    const ownerInfo = await inspectPath(root, `${LOCK_NAME}/owner.json`);
    if (!ownerInfo?.isFile()) throw new Error('Publish lock owner is unavailable; leave the lock intact');
    const owner = JSON.parse(await readFile(path.join(root, LOCK_NAME, 'owner.json'), 'utf8'));
    if (typeof owner.token !== 'string' || !owner.token || !Number.isSafeInteger(owner.pid) || owner.pid < 1
        || (owner.root && owner.root !== root)) throw new Error('Publish lock owner is invalid; leave the lock intact');
    return owner;
}

async function withPublishLock(directory, { purpose = 'cleanup', token } = {}, operation) {
    const { root } = await inspectProject(directory);
    if (token) {
        const owner = await inspectPublishLock(root);
        if (!owner || owner.token !== token) throw new Error('Publish lock token does not match the owner');
        return operation(token);
    }
    const lockPath = path.join(root, LOCK_NAME);
    try { await mkdir(lockPath, { mode: 0o700 }); } catch (error) {
        if (error.code === 'EEXIST') throw new Error('Publish or cleanup already holds .cloutdock-publish.lock');
        throw error;
    }
    const ownToken = randomUUID();
    try {
        await writeFile(path.join(lockPath, 'owner.json'), JSON.stringify({ token: ownToken, pid: process.pid, purpose, createdAt: new Date().toISOString(), root }), { flag: 'wx', mode: 0o600 });
        return await operation(ownToken);
    } finally {
        // Never clear a replaced lock or take over a stale/unknown lock.
        const owner = await inspectPublishLock(root).catch(() => null);
        if (owner?.token === ownToken) await rm(lockPath, { recursive: true });
    }
}

function trackedFiles(root, relative) {
    return execFileSync('git', ['--literal-pathspecs', 'ls-files', '-z', '--', relative], {
        cwd: root, encoding: 'utf8', maxBuffer: 16 * 1024 * 1024,
    }).split('\0').filter(Boolean);
}

async function protectedPaths(root, env) {
    const paths = ['Sources', 'Resources', 'scripts', 'docs', 'tests', 'engine', 'node_modules', '.git',
        'dist/CloutDock.app', 'backups', 'sessions', 'Application Support',
        env.CLOUTDOCK_DATA_DIR, env.CLOUTDOCK_SESSION_DIR, env.CLOUTDOCK_SUPPORT_DIR, env.CLOUTDOCK_DB_PATH, env.DB_PATH]
        .filter(Boolean).map(filename => path.resolve(root, filename));
    return [...paths, ...await Promise.all(paths.map(canonicalFilesystemPath))];
}

function protectedName(relative) {
    const name = path.basename(relative);
    // SwiftPM's exact generated build database is disposable, not app storage.
    if (/^\.build\/(?:build\.db|out\/Intermediates\.noindex\/XCBuildData\/build\.db)(?:-(?:wal|shm|journal))?$/.test(relative.split(path.sep).join('/'))) return false;
    return /\.(?:sqlite3?|db|sql)(?:$|[-.])/i.test(name)
        || /(?:^|[._-])backups?(?:$|[._-])|\.(?:bak|backup)(?:$|\.)/i.test(name)
        || /^(?:\.env(?:\..*)?|\.(?:git)?keep|sessions?|userdata|user-data|application support|state\.json|cookies\.json)$/i.test(name);
}

async function scanGenerated(root, relative) {
    const filename = path.join(root, relative);
    if (protectedName(relative)) throw new Error(`Contains protected data or a keep marker: ${relative}`);
    const info = await lstat(filename);
    if (info.isSymbolicLink()) return info.size; // Count/unlink the link, never its destination.
    if (!info.isFile() && !info.isDirectory()) throw new Error(`Unexpected generated file type: ${relative}`);
    if (!info.isDirectory()) return info.size;
    let bytes = 0;
    for (const name of await readdir(filename)) bytes += await scanGenerated(root, path.join(relative, name));
    return bytes;
}

function readProcesses() {
    const rows = field => execFileSync('ps', ['-axww', '-o', `pid=,${field}=`], { encoding: 'utf8', maxBuffer: 16 * 1024 * 1024 })
        .split('\n').flatMap(line => { const match = line.match(/^\s*(\d+)\s+(.+)$/); return match ? [[Number(match[1]), match[2].trim()]] : []; });
    const commands = new Map(rows('command'));
    return rows('comm').map(([pid, executable]) => ({ pid, executable, command: commands.get(pid) || executable }));
}

async function canonicalFilesystemPath(filename) {
    // macOS may report /var while realpath(checkout) uses /private/var.
    // A moved running bundle or future data file may not exist at its old path.
    let current = filename;
    const suffix = [];
    while (true) {
        try { return path.join(await realpath(current), ...suffix); } catch (error) {
            if (!['ENOENT', 'ENOTDIR'].includes(error.code)) throw error;
            const parent = path.dirname(current);
            if (parent === current) return filename;
            suffix.unshift(path.basename(current));
            current = parent;
        }
    }
}

async function normalizedProcesses(records) {
    return Promise.all(records.map(async record => {
        if (!record.executable || !path.isAbsolute(record.executable)) return record;
        return { ...record, executable: await canonicalFilesystemPath(record.executable) };
    }));
}

function commandWords(command) {
    return (command.match(/"[^"]*"|'[^']*'|\S+/g) || []).map(word => word.replace(/^(['"])(.*)\1$/, '$2'));
}

function activeBuild(processes) {
    return processes.find(record => {
        const executable = path.basename(record.executable || '');
        if (['swiftc', 'swift-frontend', 'swift-build', 'swift-test', 'swift-package', 'llbuild'].includes(executable)) return true;
        const words = commandWords(record.command || '');
        if (executable === 'swift' && ['build', 'test', 'run', 'package'].includes(words[1])) return true;
        // Only a shell's actual script argument can identify our build script.
        return ['bash', 'sh', 'zsh'].includes(executable) && path.basename(words[1] || '') === 'build-macos.sh';
    });
}

function processUsing(root, relative, processes, kind) {
    const absolute = path.join(root, relative);
    return processes.find(({ executable }) => executable && path.isAbsolute(executable) && (
        isInside(absolute, executable)
        // A running app moved to *.previous.app can retain its original comm path.
        || kind === 'previous-app' && isInside(path.join(root, 'dist'), executable) && path.basename(executable) === 'CloutDock'
    ));
}

async function sha256(filename) {
    const hash = createHash('sha256');
    for await (const chunk of createReadStream(filename)) hash.update(chunk);
    return hash.digest('hex');
}

function olderThan(version, current) {
    if (!VERSION.test(version) || !VERSION.test(current)) return false;
    const left = version.split('.').map(BigInt), right = current.split('.').map(BigInt);
    const index = left.findIndex((part, i) => part !== right[i]);
    return index >= 0 && left[index] < right[index];
}

async function githubRelease(tag, root) {
    try {
        return JSON.parse(execFileSync('gh', ['api', '--hostname', 'github.com', `repos/${REPOSITORY}/releases/tags/${encodeURIComponent(tag)}`], {
            cwd: root, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'], timeout: 30_000, maxBuffer: 8 * 1024 * 1024,
        }));
    } catch (error) {
        if (String(error.stderr).includes('HTTP 404')) return null;
        throw new Error('GitHub release verification unavailable; retained the local DMG');
    }
}

async function listDirectory(root, relative, skipped) {
    try {
        const info = await inspectPath(root, relative);
        if (!info) return [];
        if (!info.isDirectory()) throw new Error('Expected a generated directory');
        return (await readdir(path.join(root, relative))).sort();
    } catch (error) { skipped.push({ path: relative, reason: error.message }); return []; }
}

async function checkCandidate(root, candidate, env, processes) {
    const info = await inspectPath(root, candidate.path);
    if (!info) return null;
    if (candidate.kind === 'node-archive' || candidate.kind === 'release-dmg' ? !info.isFile() : !info.isDirectory()) throw new Error('Unexpected generated output type');
    const absolute = path.join(root, candidate.path);
    if ((await protectedPaths(root, env)).some(protectedPath => overlaps(absolute, protectedPath))) throw new Error('Overlaps protected source or application data');
    const tracked = trackedFiles(root, candidate.path);
    if (tracked.length) throw new Error(`Contains tracked files: ${tracked.slice(0, 3).join(', ')}`);
    const busy = processUsing(root, candidate.path, processes, candidate.kind)
        || candidate.kind === 'build-cache' && activeBuild(processes);
    if (busy) throw new Error(`Active process PID ${busy.pid || '?'}: ${busy.executable}`);
    if (candidate.kind === 'previous-app') {
        const markerInfo = await inspectPath(root, `${candidate.path}/Contents/Info.plist`);
        if (!markerInfo?.isFile()) throw new Error('Previous app has no regular bundle identity marker');
        const marker = await readFile(path.join(root, candidate.path, 'Contents/Info.plist'), 'utf8');
        if (!new RegExp(`<key>CFBundleIdentifier</key>\\s*<string>${BUNDLE_ID.replaceAll('.', '\\.')}</string>`).test(marker)) throw new Error('Previous app has an unrecognized bundle identifier');
    }
    return { ...candidate, bytes: await scanGenerated(root, candidate.path) };
}

async function planCleanup({ root: directory = PROJECT, env = process.env, processRecords, getRelease = githubRelease } = {}) {
    const { root, manifest } = await inspectProject(directory);
    const lock = await inspectPublishLock(root);
    const processes = await normalizedProcesses(processRecords ?? readProcesses());
    const candidates = generatedDirectories.map(filename => ({ path: filename, kind: 'build-cache' }));
    const skipped = [], preservedReleases = [];
    for (const name of await listDirectory(root, '.cache', skipped)) {
        const match = NODE_CACHE.exec(name);
        if (match) candidates.push({ path: `.cache/${name}`, kind: match[1] ? 'node-archive' : 'node-runtime' });
    }
    for (const name of await listDirectory(root, 'dist', skipped)) {
        if (PREVIOUS_APP.test(name)) candidates.push({ path: `dist/${name}`, kind: 'previous-app' });
    }
    const releasesPath = 'dist/releases';
    for (const folder of await listDirectory(root, releasesPath, skipped)) {
        const version = folder.startsWith('v') ? folder.slice(1) : '';
        const relative = `${releasesPath}/${folder}`;
        if (!olderThan(version, manifest.version)) {
            preservedReleases.push({ path: relative, reason: 'Current, newer or unrecognized release version' });
            continue;
        }
        for (const name of await listDirectory(root, relative, skipped)) {
            const match = RELEASE_DMG.exec(name), filename = `${relative}/${name}`;
            if (!match || match[1] !== version) {
                preservedReleases.push({ path: filename, reason: 'Unrecognized release file or metadata' });
                continue;
            }
            candidates.push({ path: filename, kind: 'release-dmg', tag: folder, name });
        }
    }
    const entries = [];
    for (const candidate of candidates) {
        try {
            const entry = await checkCandidate(root, candidate, env, processes);
            if (!entry) continue;
            if (candidate.kind === 'release-dmg') {
                entry.digest = await sha256(path.join(root, candidate.path));
                const release = await getRelease(candidate.tag, root);
                const asset = release?.assets?.find(item => item.name === candidate.name);
                if (release?.tag_name !== candidate.tag || release.draft !== false || release.prerelease !== false
                    || !release.published_at || asset?.state !== 'uploaded' || asset.digest !== `sha256:${entry.digest}`) throw new Error('No published GitHub asset with the exact local SHA-256');
            }
            entries.push(entry);
        } catch (error) {
            (candidate.kind === 'release-dmg' ? preservedReleases : skipped).push({ path: candidate.path, reason: error.message });
        }
    }
    return { root, currentVersion: manifest.version, dryRun: true, entries, targets: entries.map(entry => entry.path),
        bytes: entries.reduce((sum, entry) => sum + entry.bytes, 0), skipped, preservedReleases,
        lock: lock ? { pid: lock.pid, purpose: lock.purpose, createdAt: lock.createdAt } : null };
}

async function cleanup({ root = PROJECT, apply = false, publishLockToken, ...dependencies } = {}) {
    if (!apply) return { ...await planCleanup({ root, ...dependencies }), removed: [] };
    return withPublishLock(root, { purpose: 'cleanup', token: publishLockToken }, async () => {
        const plan = await planCleanup({ root, ...dependencies });
        const removed = [];
        // Plan again under the shared lock. Recheck every boundary before unlinking;
        // a plan printed earlier never authorizes a later deletion.
        for (const entry of plan.entries) {
            try {
                const processes = await normalizedProcesses(dependencies.processRecords ?? readProcesses());
                const checked = await checkCandidate(plan.root, entry, dependencies.env ?? process.env, processes);
                if (!checked) continue;
                if (entry.digest && await sha256(path.join(plan.root, entry.path)) !== entry.digest) throw new Error('DMG changed after GitHub verification');
                await rm(path.join(plan.root, entry.path), { recursive: true, force: true });
                removed.push(entry.path);
            } catch (error) { plan.skipped.push({ path: entry.path, reason: error.message }); }
        }
        return { ...plan, dryRun: false, removed };
    });
}

function formatCleanupReport(result) {
    const selected = result.dryRun ? result.entries : result.entries.filter(entry => result.removed.includes(entry.path));
    const bytes = selected.reduce((sum, entry) => sum + entry.bytes, 0), verb = result.dryRun ? 'Would remove' : 'Removed';
    return [`${verb} ${selected.length} generated paths (${(bytes / 1024 ** 2).toFixed(1)} MiB).`,
        ...selected.map(entry => `${verb}: ${entry.path} (${(entry.bytes / 1024 ** 2).toFixed(1)} MiB)`),
        ...[...result.skipped, ...result.preservedReleases].map(item => `Kept ${item.path}: ${item.reason}`),
        ...(result.dryRun && result.lock ? [`Publish/cleanup lock is held by PID ${result.lock.pid}; this dry-run changes nothing.`] : []),
        'Preserved current/unverified releases, the current app, source, dependencies, databases, backups, sessions and unrecognized cache data.'].join('\n');
}

async function main() {
    const { values } = parseArgs({ options: { apply: { type: 'boolean' }, 'dry-run': { type: 'boolean' }, help: { type: 'boolean', short: 'h' } } });
    if (values.help) {
        console.log('Usage: npm run cleanup -- [--dry-run | --apply]\n\nDefaults to a read-only plan. --apply removes only recognized disposable build/runtime/test output and inactive previous CloutDock bundles. Older release DMGs require an exact SHA-256 match with a published GitHub asset. Current/unverified releases, dependencies and user data are retained. Publish and cleanup share a lock.');
        return;
    }
    if (values.apply && values['dry-run']) throw new Error('Choose either --apply or --dry-run');
    console.log(formatCleanupReport(await cleanup({ apply: values.apply === true, publishLockToken: process.env.CLOUTDOCK_PUBLISH_LOCK_TOKEN })));
}

module.exports = { PROJECT, LOCK_NAME, generatedDirectories, cleanup, planCleanup, formatCleanupReport, withPublishLock, olderThan };
if (require.main === module) main().catch(error => { console.error(`Cleanup: ${error.message}`); process.exitCode = 1; });

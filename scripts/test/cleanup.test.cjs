'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const { createHash } = require('node:crypto');
const { access, mkdir, mkdtemp, readFile, rm, symlink, writeFile } = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const { cleanup, planCleanup, withPublishLock, formatCleanupReport } = require('../cleanup.cjs');

const marker = '<plist><dict><key>CFBundleIdentifier</key><string>at.oliverjessner.cloutdock</string></dict></plist>';
const absent = async filename => access(filename).then(() => false, () => true);
const digest = value => createHash('sha256').update(value).digest('hex');
const options = root => ({ root, env: {}, processRecords: [], getRelease: async () => null });

async function fixture(t) {
    const root = await mkdtemp(path.join(os.tmpdir(), 'cloutdock-cleanup-'));
    t.after(() => rm(root, { recursive: true, force: true }));
    await mkdir(path.join(root, 'Resources'));
    await writeFile(path.join(root, 'package.json'), JSON.stringify({ name: 'cloutdock', version: '2.0.0' }));
    await writeFile(path.join(root, 'Package.swift'), 'let package = Package(name: "CloutDock")');
    await writeFile(path.join(root, 'Resources/Info.plist'), marker);
    execFileSync('git', ['init', '-q', root]);
    return root;
}

async function file(root, relative, contents = 'generated') {
    const target = path.join(root, relative);
    await mkdir(path.dirname(target), { recursive: true });
    await writeFile(target, contents);
    return target;
}

async function app(root, name = 'CloutDock.previous.app', identity = marker) {
    await file(root, `dist/${name}/Contents/Info.plist`, identity);
    await file(root, `dist/${name}/Contents/MacOS/CloutDock`, 'executable fixture');
}

function published(version, name, contents) {
    return { tag_name: `v${version}`, draft: false, prerelease: false, published_at: '2026-01-01T00:00:00Z',
        assets: [{ name, state: 'uploaded', digest: `sha256:${digest(contents)}` }] };
}

test('default cleanup only plans allowlisted paths, preserving releases, dependencies and unknown cache data', async t => {
    const root = await fixture(t);
    const generated = ['.build/release/CloutDock', '.build/build.db', '.swiftpm/cache/generated', 'coverage/report.html',
        'test-results/results.txt', 'playwright-report/index.html', '.cache/node-v26.13.1-darwin-arm64/bin/node',
        '.cache/node-v26.13.1-darwin-arm64.tar.gz', '.cache/node-v26.13.1-darwin-x64.tar.gz.download'];
    for (const relative of generated) await file(root, relative);
    const retained = ['dist/CloutDock.app/Contents/MacOS/CloutDock', 'dist/releases/v2.0.0/CloutDock-2.0.0-arm64.dmg',
        '.cache/sqlite-static-native-qa/CloutDock.sqlite', '.cache/keep.log', 'engine/node_modules/fetchary/index.js', 'node_modules/example/index.js'];
    for (const relative of retained) await file(root, relative);
    const result = await cleanup(options(root));
    assert.equal(result.dryRun, true);
    assert.equal(result.removed.length, 0);
    assert.deepEqual(result.targets.sort(), ['.build', 'coverage', 'test-results', 'playwright-report',
        '.cache/node-v26.13.1-darwin-arm64', '.cache/node-v26.13.1-darwin-arm64.tar.gz', '.cache/node-v26.13.1-darwin-x64.tar.gz.download'].sort());
    for (const relative of [...generated, ...retained]) assert.equal(await absent(path.join(root, relative)), false, relative);
    assert.equal(await absent(path.join(root, '.cloutdock-publish.lock')), true);
    assert.match(formatCleanupReport(result), /Would remove/);
});

test('SwiftPM workspace configuration is retained even when untracked', async t => {
    const root = await fixture(t);
    const configuration = await file(root, '.swiftpm/configuration/registries.json', '{"local":"configuration"}');
    await file(root, '.swiftpm/xcode/xcuserdata/developer.xcuserdatad/Breakpoints.xcbkptlist');
    await file(root, '.build/build.db');
    const result = await cleanup({ ...options(root), apply: true });
    assert.deepEqual(result.removed, ['.build']);
    assert.equal(await readFile(configuration, 'utf8'), '{"local":"configuration"}');
});

test('apply removes only generated fixtures and releases its standalone lock', async t => {
    const root = await fixture(t);
    await file(root, '.build/build.db');
    await file(root, '.cache/node-v26.13.1-darwin-arm64/bin/node');
    await file(root, '.cache/qa/state.sqlite', 'actual user data');
    await app(root, 'CloutDock.app');
    const result = await cleanup({ ...options(root), apply: true });
    assert.equal(result.dryRun, false);
    assert.deepEqual(result.removed.sort(), ['.build', '.cache/node-v26.13.1-darwin-arm64'].sort());
    assert.equal(await absent(path.join(root, '.build')), true);
    assert.equal(await readFile(path.join(root, '.cache/qa/state.sqlite'), 'utf8'), 'actual user data');
    assert.equal(await absent(path.join(root, 'dist/CloutDock.app')), false);
    assert.equal(await absent(path.join(root, '.cloutdock-publish.lock')), true);
});

test('tracked generated settings and any protected content prevent deletion of their candidate', async t => {
    const root = await fixture(t);
    await file(root, '.cache/node-v26.13.1-darwin-x64/configuration/settings.json');
    execFileSync('git', ['add', '--', '.cache/node-v26.13.1-darwin-x64/configuration/settings.json'], { cwd: root });
    await file(root, '.build/qa/state.sqlite');
    await file(root, 'coverage/.keep');
    await file(root, 'test-results/.env.local');
    await file(root, '.cache/node-v26.13.1-darwin-arm64/backups/export.json');
    await file(root, 'playwright-report/okay.html');
    const result = await cleanup({ ...options(root), apply: true });
    assert.deepEqual(result.removed, ['playwright-report']);
    assert.match(result.skipped.find(item => item.path === '.cache/node-v26.13.1-darwin-x64').reason, /tracked/i);
    for (const relative of ['.build', 'coverage', 'test-results', '.cache/node-v26.13.1-darwin-arm64']) {
        assert.match(result.skipped.find(item => item.path === relative).reason, /protected/i);
        assert.equal(await absent(path.join(root, relative)), false);
    }
});

test('configured user data inside a generated directory prevents cleanup of its parent', async t => {
    const root = await fixture(t);
    await file(root, '.build/application-data/value.txt');
    const result = await cleanup({ ...options(root), env: { CLOUTDOCK_DATA_DIR: path.join(root, '.build/application-data') }, apply: true });
    assert.deepEqual(result.removed, []);
    assert.match(result.skipped.find(item => item.path === '.build').reason, /protected/);
});

test('database backups and compressed/exported SQL are protected even with additional suffixes', async t => {
    const root = await fixture(t);
    for (const name of ['state.sqlite.backup', 'old.db.bak', 'export.sql.gz', 'account-backup.json', 'state.json', 'cookies.json']) {
        await file(root, `.cache/node-v26.13.1-darwin-arm64/${name}`);
        const result = await cleanup({ ...options(root), apply: true });
        assert.deepEqual(result.removed, []);
        assert.match(result.skipped[0].reason, /protected/);
        assert.equal(await absent(path.join(root, `.cache/node-v26.13.1-darwin-arm64/${name}`)), false);
        await rm(path.join(root, `.cache/node-v26.13.1-darwin-arm64/${name}`));
    }
});

test('only exact SwiftPM/Xcode-generated database paths are disposable', async t => {
    const root = await fixture(t), generated = '.build/out/Intermediates.noindex/XCBuildData/build.db';
    for (const suffix of ['', '-wal', '-shm', '-journal']) await file(root, generated + suffix);
    const disposable = await cleanup({ ...options(root), apply: true });
    assert.deepEqual(disposable.removed, ['.build']);
    for (const relative of ['.build/out/other/build.db', generated + '.backup']) {
        await file(root, relative, 'preserved database');
        const protectedPlan = await cleanup({ ...options(root), apply: true });
        assert.deepEqual(protectedPlan.removed, []);
        assert.match(protectedPlan.skipped.find(item => item.path === '.build').reason, /protected/);
        assert.equal(await readFile(path.join(root, relative), 'utf8'), 'preserved database');
        await rm(path.join(root, '.build'), { recursive: true });
    }
});

test('symlink candidates and ancestors are retained, and nested links are never followed', async t => {
    const root = await fixture(t), outside = await mkdtemp(path.join(os.tmpdir(), 'cloutdock-protected-'));
    t.after(() => rm(outside, { recursive: true, force: true }));
    await file(outside, 'precious.txt', 'preserve');
    await symlink(outside, path.join(root, 'coverage'));
    await symlink(outside, path.join(root, '.cache'));
    await file(root, '.build/disposable.txt');
    await symlink(outside, path.join(root, '.build/external-reference'));
    const result = await cleanup({ ...options(root), apply: true });
    assert.deepEqual(result.removed, ['.build']);
    assert.match(result.skipped.find(item => item.path === 'coverage').reason, /Symbolic link/);
    assert.match(result.skipped.find(item => item.path === '.cache').reason, /Symbolic link/);
    assert.equal(await readFile(path.join(outside, 'precious.txt'), 'utf8'), 'preserve');
    assert.equal(await absent(path.join(root, 'coverage')), false);
});

test('running current app allows build-cache cleanup but retains moved previous bundles', async t => {
    const root = await fixture(t);
    await file(root, '.build/release/CloutDock');
    await app(root);
    const executable = path.join(root, 'dist/CloutDock.app/Contents/MacOS/CloutDock');
    const result = await cleanup({ ...options(root), apply: true, processRecords: [{ pid: 123, executable, command: executable }] });
    assert.deepEqual(result.removed, ['.build']);
    assert.match(result.skipped.find(item => item.path === 'dist/CloutDock.previous.app').reason, /PID 123/);
    assert.equal(await absent(path.join(root, 'dist/CloutDock.previous.app')), false);
});

test('actual executable ownership blocks only its generated path; command-string matches do not', async t => {
    const root = await fixture(t);
    await file(root, '.build/release/CloutDock');
    await file(root, 'coverage/report');
    const executable = path.join(root, '.build/release/CloutDock');
    const busy = await planCleanup({ ...options(root), processRecords: [{ pid: 44, executable, command: executable }] });
    assert.equal(busy.targets.includes('.build'), false);
    assert.equal(busy.targets.includes('coverage'), true);
    const unrelated = await planCleanup({ ...options(root), processRecords: [
        { pid: 45, executable: '/bin/echo', command: `/bin/echo ${executable} swift build` },
        { pid: 46, executable: '/usr/local/bin/node', command: `node -e 'console.log("build-macos.sh ${executable}")'` },
    ] });
    assert.equal(unrelated.targets.includes('.build'), true);
});

test('an active compiler or build shell prevents build output deletion', async t => {
    const root = await fixture(t);
    await file(root, '.build/release/CloutDock');
    for (const record of [
        { pid: 1, executable: '/usr/bin/swift', command: '/usr/bin/swift build --configuration release' },
        { pid: 2, executable: '/usr/bin/swift-frontend', command: '/usr/bin/swift-frontend -c source.swift' },
        { pid: 3, executable: '/bin/bash', command: '/bin/bash scripts/build-macos.sh' },
    ]) {
        const result = await planCleanup({ ...options(root), processRecords: [record] });
        assert.deepEqual(result.targets, []);
        assert.match(result.skipped[0].reason, /Active process/);
    }
});

test('only recognized inactive untracked previous bundles with CloutDock identity can be pruned', async t => {
    const root = await fixture(t);
    await app(root);
    await app(root, 'CloutDock.previous.20261201-120000.app');
    await app(root, 'CloutDock.previous.unknown.app');
    await app(root, 'CloutDock.previous.20261201-130000.app', '<plist>other.bundle</plist>');
    const result = await cleanup({ ...options(root), apply: true });
    assert.deepEqual(result.removed.sort(), ['dist/CloutDock.previous.app', 'dist/CloutDock.previous.20261201-120000.app'].sort());
    assert.equal(await absent(path.join(root, 'dist/CloutDock.previous.unknown.app')), false);
    assert.match(result.skipped.find(item => item.path.endsWith('130000.app')).reason, /unrecognized bundle/);
});

test('old DMGs require exact published digest; current, newer, unknown files and metadata stay', async t => {
    const root = await fixture(t);
    const old = 'CloutDock-1.0.0-arm64.dmg';
    await file(root, `dist/releases/v1.0.0/${old}`, 'published bytes');
    await file(root, 'dist/releases/v1.0.0/CloutDock-1.0.0-x64.dmg', 'not published');
    await file(root, 'dist/releases/v1.0.0/release.json', '{}');
    await file(root, 'dist/releases/v2.0.0/CloutDock-2.0.0-arm64.dmg');
    await file(root, 'dist/releases/v3.0.0/CloutDock-3.0.0-arm64.dmg');
    await file(root, 'dist/releases/unknown/original.dmg');
    const calls = [];
    const result = await cleanup({ ...options(root), apply: true, getRelease: async tag => { calls.push(tag); return published('1.0.0', old, 'published bytes'); } });
    assert.deepEqual(result.removed, [`dist/releases/v1.0.0/${old}`]);
    assert.equal(calls.every(tag => tag === 'v1.0.0'), true);
    assert.equal(await absent(path.join(root, 'dist/releases/v1.0.0/release.json')), false);
    assert.equal(await absent(path.join(root, 'dist/releases/v2.0.0/CloutDock-2.0.0-arm64.dmg')), false);
    assert.equal(await absent(path.join(root, 'dist/releases/v3.0.0/CloutDock-3.0.0-arm64.dmg')), false);
    assert.equal(await absent(path.join(root, 'dist/releases/unknown/original.dmg')), false);
    assert.equal(await absent(path.join(root, 'dist/releases/v1.0.0')), false);
});

test('draft/prerelease/unpublished releases and remote failures retain local DMGs', async t => {
    const root = await fixture(t), name = 'CloutDock-1.0.0-arm64.dmg';
    await file(root, `dist/releases/v1.0.0/${name}`, 'bytes');
    const remote = published('1.0.0', name, 'bytes');
    for (const response of [{ ...remote, draft: true }, { ...remote, prerelease: true }, { ...remote, published_at: null },
        { ...remote, assets: [{ ...remote.assets[0], state: 'new' }] }, null]) {
        const result = await cleanup({ ...options(root), apply: true, getRelease: async () => response });
        assert.deepEqual(result.removed, []);
        assert.equal(await absent(path.join(root, `dist/releases/v1.0.0/${name}`)), false);
    }
    const result = await cleanup({ ...options(root), apply: true, getRelease: async () => { throw new Error('offline'); } });
    assert.match(result.preservedReleases[0].reason, /offline/);
});

test('DMG changed after remote verification is preserved on the final deletion check', async t => {
    const root = await fixture(t), name = 'CloutDock-1.0.0-arm64.dmg', relative = `dist/releases/v1.0.0/${name}`;
    const filename = await file(root, relative, 'first bytes');
    const result = await cleanup({ ...options(root), apply: true, getRelease: async () => {
        await writeFile(filename, 'new bytes');
        return published('1.0.0', name, 'first bytes');
    } });
    assert.deepEqual(result.removed, []);
    assert.match(result.skipped.find(item => item.path === relative).reason, /changed after/);
    assert.equal(await readFile(filename, 'utf8'), 'new bytes');
});

test('shared lock excludes standalone cleanup and accepts only its exact publisher token', async t => {
    const root = await fixture(t);
    await file(root, '.build/generated');
    await withPublishLock(root, { purpose: 'publish' }, async token => {
        const dry = await cleanup(options(root));
        assert.equal(dry.lock.purpose, 'publish');
        await assert.rejects(cleanup({ ...options(root), apply: true }), /already holds/);
        await assert.rejects(cleanup({ ...options(root), apply: true, publishLockToken: 'wrong-token' }), /does not match/);
        const result = await cleanup({ ...options(root), apply: true, publishLockToken: token });
        assert.deepEqual(result.removed, ['.build']);
        assert.equal(await absent(path.join(root, '.cloutdock-publish.lock')), false);
    });
    assert.equal(await absent(path.join(root, '.cloutdock-publish.lock')), true);
});

test('lock is released after failure and symlink/foreign locks are never taken over', async t => {
    const root = await fixture(t);
    await assert.rejects(withPublishLock(root, { purpose: 'publish' }, async () => { throw new Error('publish failed'); }), /publish failed/);
    assert.equal(await absent(path.join(root, '.cloutdock-publish.lock')), true);
    await mkdir(path.join(root, 'foreign'));
    await symlink(path.join(root, 'foreign'), path.join(root, '.cloutdock-publish.lock'));
    await assert.rejects(cleanup({ ...options(root), apply: true }), /already holds/);
    await assert.rejects(planCleanup(options(root)), /Symbolic link/);
    assert.equal(await absent(path.join(root, 'foreign')), false);
});

test('project identity and exact Git checkout root are required', async t => {
    const root = await fixture(t);
    await writeFile(path.join(root, 'package.json'), JSON.stringify({ name: 'other', version: '2.0.0' }));
    await assert.rejects(cleanup(options(root)), /CloutDock project root/);
    const nested = path.join(root, 'nested');
    await mkdir(path.join(nested, 'Resources'), { recursive: true });
    await writeFile(path.join(nested, 'package.json'), JSON.stringify({ name: 'cloutdock', version: '2.0.0' }));
    await writeFile(path.join(nested, 'Package.swift'), 'Package(name: "CloutDock")');
    await writeFile(path.join(nested, 'Resources/Info.plist'), marker);
    await assert.rejects(cleanup(options(nested)), /root of the Git checkout/);
});

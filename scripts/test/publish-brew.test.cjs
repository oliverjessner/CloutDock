'use strict';

const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const { createHash } = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { test } = require('node:test');
const { inspectLocalTap, publishBrew, renderCask, selectReleaseAsset, updateTapReadme } = require('../publish-brew.cjs');

const VERSION = '0.1.0';
const REPOSITORY = 'oliverjessner/CloutDock';
const NAME = `CloutDock-${VERSION}-arm64.dmg`;
const URL = `https://github.com/${REPOSITORY}/releases/download/v${VERSION}/${NAME}`;
const BYTES = Buffer.from('CloutDock ARM64 release fixture\n');
const SHA = createHash('sha256').update(BYTES).digest('hex');
const realGit = spawnSync('which', ['git'], { encoding: 'utf8' }).stdout.trim();
const README = `# Existing tap\n\n## Installable Packages\n\n| Name | Type | Description | Installation |\n| --- | --- | --- | --- |\n| \`other\` | Cask | Keep this row | \`brew install --cask other\` |\n\nShort names:\n\n\`\`\`sh\nbrew install --cask other\n\`\`\`\n\n## Other Cask\n\nKeep this paragraph exactly.\n`;

function release(changes = {}) {
    return { tag_name: `v${VERSION}`, draft: false, prerelease: false, published_at: '2026-12-01T10:00:00Z',
        assets: [{ id: 1, name: NAME, size: BYTES.length, state: 'uploaded', digest: `sha256:${SHA}`, browser_download_url: URL }], ...changes };
}

function git(directory, args) {
    const result = spawnSync(realGit, args, { cwd: directory, encoding: 'utf8' });
    assert.equal(result.status, 0, `${args.join(' ')}: ${result.stderr}`);
    return result.stdout.trim();
}

async function fixture(action) {
    const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'cloutdock-brew-test-'));
    const tap = path.join(directory, 'tap'), origin = path.join(directory, 'origin.git');
    const project = path.join(directory, 'project'), bin = path.join(directory, 'bin');
    fs.mkdirSync(tap); fs.mkdirSync(project); fs.mkdirSync(bin); fs.mkdirSync(path.join(directory, 'empty-hooks'));
    fs.writeFileSync(path.join(project, 'package.json'), JSON.stringify({ name: 'cloutdock', version: VERSION }));
    git(directory, ['init', '--bare', '--initial-branch=main', origin]);
    git(tap, ['init', '--initial-branch=main']);
    git(tap, ['config', 'user.name', 'Publisher fixture']);
    git(tap, ['config', 'user.email', 'publisher@example.invalid']);
    git(tap, ['config', 'commit.gpgsign', 'false']);
    git(tap, ['config', 'core.hooksPath', path.join(directory, 'empty-hooks')]);
    fs.mkdirSync(path.join(tap, 'Casks'));
    fs.writeFileSync(path.join(tap, 'Casks/other.rb'), 'Keep this unrelated cask.\n');
    fs.writeFileSync(path.join(tap, 'README.md'), README);
    git(tap, ['add', '.']); git(tap, ['commit', '-m', 'Initial fixture']);
    git(tap, ['remote', 'add', 'origin', 'https://github.com/oliverjessner/homebrew-tap.git']);
    git(tap, ['push', origin, 'HEAD:refs/heads/main']);
    git(tap, ['update-ref', 'refs/remotes/origin/main', 'HEAD']);
    const releaseFile = path.join(directory, 'release.json'), payload = path.join(directory, 'payload.dmg');
    fs.writeFileSync(releaseFile, JSON.stringify(release())); fs.writeFileSync(payload, BYTES);
    const log = path.join(directory, 'commands.jsonl'); fs.writeFileSync(log, '');
    const prefix = `#!${process.execPath}\n'use strict';\nconst fs=require('node:fs'); const path=require('node:path'); const {spawnSync}=require('node:child_process'); const args=process.argv.slice(2); fs.appendFileSync(process.env.BREW_FIXTURE_LOG,JSON.stringify({command:path.basename(process.argv[1]),args})+'\\n');\n`;
    fs.writeFileSync(path.join(bin, 'gh'), prefix + `
if(args[0]==='auth'){process.exit(0)}
if(args[0]==='api'){
 const route=args.find(value=>value.startsWith('repos/'));
 if(route==='repos/oliverjessner/CloutDock/releases/tags/v0.1.0'){process.stdout.write(fs.readFileSync(process.env.BREW_FIXTURE_RELEASE));process.exit(0)}
 if(route==='repos/oliverjessner/homebrew-tap'){console.log(JSON.stringify({default_branch:'main',permissions:{push:true}}));process.exit(0)}
 throw new Error('Unexpected API route: '+route);
}
if(args[0]==='release'&&args[1]==='download'){
 if(args[args.indexOf('--repo')+1]!=='oliverjessner/CloutDock')throw new Error('Wrong release repo');
 const dest=args[args.indexOf('--dir')+1],name=args[args.indexOf('--pattern')+1];
 fs.mkdirSync(dest,{recursive:true});fs.copyFileSync(process.env.BREW_FIXTURE_PAYLOAD,path.join(dest,name));process.exit(0);
}
throw new Error('Unexpected gh command');
`, { mode: 0o755 });
    fs.writeFileSync(path.join(bin, 'brew'), prefix + `
if(args[0]==='--version'){console.log('Homebrew fixture');process.exit(0)}
if(args[0]==='style'){
 if(process.env.BREW_FIXTURE_STYLE_FAIL){console.error('fixture style failure');process.exit(1)}
 if(!fs.readFileSync(args[1],'utf8').includes('app "CloutDock.app"'))process.exit(1);
 process.exit(0);
}
throw new Error('Unexpected brew command');
`, { mode: 0o755 });
    fs.writeFileSync(path.join(bin, 'ruby'), prefix + `
if(args[0]!=='-c')throw new Error('Expected syntax check');
if(process.env.BREW_FIXTURE_SYNTAX_FAIL){console.error('fixture syntax failure');process.exit(1)}
console.log('Syntax OK');
`, { mode: 0o755 });
    fs.writeFileSync(path.join(bin, 'git'), prefix + `
let forwarded=args;
if(args[0]==='fetch')forwarded=['fetch','--no-tags',process.env.BREW_FIXTURE_ORIGIN,'refs/heads/main:refs/remotes/origin/main'];
if(args[0]==='push'){
 if(process.env.BREW_FIXTURE_PUSH_FAIL){console.error('fixture push failure');process.exit(1)}
 if(!new RegExp('^[a-f0-9]{40}:refs/heads/main$').test(args[2]))throw new Error('Push must anchor the checked publication commit');
 forwarded=['push',process.env.BREW_FIXTURE_ORIGIN,args[2]];
}
const result=spawnSync(process.env.BREW_FIXTURE_GIT,forwarded,{stdio:'inherit'});if(result.error)throw result.error;process.exit(result.status??1);
`, { mode: 0o755 });
    const variables = { PATH: bin + path.delimiter + process.env.PATH, BREW_FIXTURE_LOG: log,
        BREW_FIXTURE_ORIGIN: origin, BREW_FIXTURE_GIT: realGit, BREW_FIXTURE_RELEASE: releaseFile, BREW_FIXTURE_PAYLOAD: payload,
        BREW_FIXTURE_STYLE_FAIL: undefined, BREW_FIXTURE_SYNTAX_FAIL: undefined, BREW_FIXTURE_PUSH_FAIL: undefined };
    const previous = Object.fromEntries(Object.keys(variables).map(key => [key, process.env[key]]));
    for (const [key, value] of Object.entries(variables)) { if (value === undefined) delete process.env[key]; else process.env[key] = value; }
    const context = { directory, tap, origin, project, bin, releaseFile, payload,
        commands: () => fs.readFileSync(log, 'utf8').trim().split('\n').filter(Boolean).map(line => JSON.parse(line)),
        publish: options => publishBrew({ root: project, tapDirectory: tap, ...options }) };
    try { await action(context); }
    finally {
        for (const [key, value] of Object.entries(previous)) { if (value === undefined) delete process.env[key]; else process.env[key] = value; }
        fs.rmSync(directory, { recursive: true, force: true });
    }
}

test('only the exact stable, uploaded CloutDock ARM64 DMG can be selected', () => {
    assert.equal(selectReleaseAsset(release(), VERSION).name, NAME);
    for (const changes of [{ draft: true }, { draft: undefined }, { prerelease: true }, { published_at: null },
        { tag_name: 'v0.2.0' }, { assets: [] }, { assets: [release().assets[0], release().assets[0]] }]) {
        assert.throws(() => selectReleaseAsset(release(changes), VERSION));
    }
    for (const changes of [{ name: 'Other-0.1.0-arm64.dmg' }, { state: 'new' }, { size: 0 },
        { browser_download_url: URL.replace('github.com', 'example.com') }, { browser_download_url: URL + '?token=bad' },
        { browser_download_url: URL.replace('CloutDock/releases', 'Other/releases') }, { digest: 'md5:bad' }]) {
        assert.throws(() => selectReleaseAsset(release({ assets: [{ ...release().assets[0], ...changes }] }), VERSION));
    }
    assert.throws(() => selectReleaseAsset(release(), VERSION, 'other-tag'));
});

test('the cask installs only the Sonoma ARM64 app, with quit and opt-in data cleanup', () => {
    const cask = renderCask({ version: VERSION, sha256: SHA, url: URL });
    assert.ok(cask.startsWith('# frozen_string_literal: true\n\ncask "cloutdock" do\n'));
    assert.match(cask, /desc "Social audience counts in your menu bar"/);
    assert.doesNotMatch(cask, /desc .*macOS/);
    assert.match(cask, /depends_on arch: :arm64/); assert.match(cask, /depends_on macos: :sonoma/);
    assert.match(cask, /CloutDock-#\{version\}-arm64\.dmg/);
    assert.match(cask, /app "CloutDock\.app"/); assert.doesNotMatch(cask, /\bbinary\b|uninstall trash/);
    assert.match(cask, /uninstall quit: "at\.oliverjessner\.cloutdock"/);
    assert.match(cask, /zap trash:[\s\S]*Application Support\/CloutDock[\s\S]*at\.oliverjessner\.cloutdock\.plist/);
    for (const version of ['../1.0.0', '01.0.0', '0.1.0-rc.1', '0.1.0\n']) assert.throws(() => renderCask({ version, sha256: SHA, url: URL }));
    assert.throws(() => renderCask({ version: VERSION, sha256: SHA, url: 'https://example.com/app.dmg' }));
});

test('README edits are scoped, complete and idempotent', () => {
    const result = updateTapReadme(README);
    assert.equal(updateTapReadme(result), result);
    assert.match(result, /\| `cloutdock` \| Cask \|/);
    assert.match(result, /brew install --cask other\nbrew install --cask cloutdock/);
    assert.match(result, /## CloutDock Cask\n[\s\S]*macOS 14 \(Sonoma\)[\s\S]*Apple Silicon/);
    assert.ok(result.includes('## Other Cask\n\nKeep this paragraph exactly.\n'));
    const old = result.replace('macOS 14 (Sonoma)', 'outdated requirement');
    assert.equal(updateTapReadme(old), result);
    assert.throws(() => updateTapReadme('# No install table'));
    assert.throws(() => updateTapReadme(README.replace('```sh', 'NO BLOCK')));
});

test('dry-run hashes the downloaded fixture and performs no tap mutation or network Git operation', async () => {
    await fixture(async fx => {
        const head = git(fx.tap, ['rev-parse', 'HEAD']);
        const output = [], log = console.log; console.log = (...args) => output.push(args.join(' '));
        let result;
        try { result = await fx.publish({ dryRun: true }); } finally { console.log = log; }
        assert.equal(result.sha256, SHA); assert.equal(result.version, VERSION);
        assert.ok(output.some(line => line.includes('cask "cloutdock"')));
        assert.equal(git(fx.tap, ['rev-parse', 'HEAD']), head);
        assert.equal(git(fx.tap, ['status', '--porcelain']), '');
        assert.equal(fs.readFileSync(path.join(fx.tap, 'README.md'), 'utf8'), README);
        assert.equal(fs.existsSync(path.join(fx.tap, 'Casks/cloutdock.rb')), false);
        assert.ok(!fx.commands().some(item => item.command === 'git' && ['fetch', 'merge', 'add', 'commit', 'push'].includes(item.args[0])));
        assert.ok(fx.commands().some(item => item.command === 'ruby' && item.args[0] === '-c'));
        assert.ok(fx.commands().some(item => item.command === 'brew' && item.args[0] === 'style'));
    });
});

test('publication commits and pushes only the two allowed tap files; rerunning is idempotent', async () => {
    await fixture(async fx => {
        const result = await fx.publish();
        assert.equal(result.published, true);
        assert.equal(git(fx.tap, ['log', '-1', '--format=%s']), `Update CloutDock cask to v${VERSION}`);
        assert.deepEqual(git(fx.tap, ['diff-tree', '--no-commit-id', '--name-only', '-r', 'HEAD']).split('\n').sort(), ['Casks/cloutdock.rb', 'README.md']);
        assert.equal(git(fx.origin, ['rev-parse', 'main']), result.head);
        assert.ok(fx.commands().some(item => item.command === 'git' && item.args[0] === 'push'
            && item.args[2] === `${result.head}:refs/heads/main`));
        assert.equal(fs.readFileSync(path.join(fx.tap, 'Casks/other.rb'), 'utf8'), 'Keep this unrelated cask.\n');
        const again = await fx.publish();
        assert.equal(again.published, false); assert.equal(again.head, result.head);
    });
});

test('failed push retries exactly the existing publication commit', async () => {
    await fixture(async fx => {
        process.env.BREW_FIXTURE_PUSH_FAIL = '1';
        await assert.rejects(fx.publish(), /fixture push failure/);
        const pending = inspectLocalTap(fx.tap, { version: VERSION, allowPendingPublication: true });
        assert.equal(pending.pendingPublication, true);
        delete process.env.BREW_FIXTURE_PUSH_FAIL;
        const retried = await fx.publish();
        assert.equal(retried.head, pending.head);
        assert.equal(git(fx.origin, ['rev-parse', 'main']), pending.head);
        assert.equal(git(fx.tap, ['rev-list', '--count', 'HEAD']), '2');
    });
});

test('digest, size, Ruby syntax and brew-style failures preserve the existing tap', async () => {
    for (const failure of ['digest', 'size', 'syntax', 'style']) {
        await fixture(async fx => {
            const previousCask = renderCask({ version: '0.0.1', sha256: SHA,
                url: 'https://github.com/oliverjessner/CloutDock/releases/download/v0.0.1/CloutDock-0.0.1-arm64.dmg' });
            fs.writeFileSync(path.join(fx.tap, 'Casks/cloutdock.rb'), previousCask);
            git(fx.tap, ['add', '.']); git(fx.tap, ['commit', '-m', 'Existing cask fixture']);
            git(fx.tap, ['push', fx.origin, 'HEAD:main']);
            git(fx.tap, ['update-ref', 'refs/remotes/origin/main', 'HEAD']);
            const head = git(fx.tap, ['rev-parse', 'HEAD']);
            if (failure === 'digest') fs.writeFileSync(fx.releaseFile, JSON.stringify(release({ assets: [{ ...release().assets[0], digest: 'sha256:' + '0'.repeat(64) }] })));
            if (failure === 'size') fs.writeFileSync(fx.payload, 'different size');
            if (failure === 'syntax') process.env.BREW_FIXTURE_SYNTAX_FAIL = '1';
            if (failure === 'style') process.env.BREW_FIXTURE_STYLE_FAIL = '1';
            await assert.rejects(fx.publish(), /SHA-256|size|syntax failure|style failure/);
            assert.equal(git(fx.tap, ['rev-parse', 'HEAD']), head);
            assert.equal(git(fx.tap, ['status', '--porcelain']), '');
            assert.equal(fs.readFileSync(path.join(fx.tap, 'README.md'), 'utf8'), README);
            assert.equal(fs.readFileSync(path.join(fx.tap, 'Casks/cloutdock.rb'), 'utf8'), previousCask);
        });
    }
});

test('wrong remote, branch, dirty files and unrelated pending commits fail without overwriting work', async () => {
    await fixture(async fx => {
        assert.throws(() => inspectLocalTap(path.join(fx.tap, 'Casks')), /root of its Git checkout/);
        git(fx.tap, ['remote', 'set-url', '--push', 'origin', 'https://github.com/other/tap.git']);
        assert.throws(() => inspectLocalTap(fx.tap), /origin/);
        git(fx.tap, ['remote', 'set-url', '--push', 'origin', 'https://github.com/oliverjessner/homebrew-tap.git']);
        git(fx.tap, ['switch', '-c', 'work']); assert.throws(() => inspectLocalTap(fx.tap), /main branch/);
        git(fx.tap, ['switch', 'main']);
        fs.writeFileSync(path.join(fx.tap, 'Casks/other.rb'), 'User changes must survive.\n');
        await assert.rejects(fx.publish(), /uncommitted/);
        assert.equal(fs.readFileSync(path.join(fx.tap, 'Casks/other.rb'), 'utf8'), 'User changes must survive.\n');
        git(fx.tap, ['add', '.']); git(fx.tap, ['commit', '-m', `Update CloutDock cask to v${VERSION}`]);
        assert.throws(() => inspectLocalTap(fx.tap, { version: VERSION, allowPendingPublication: true }), /unpublished or diverged/);
    });
});

test('a same-subject pending commit with the wrong cask is not silently amended or pushed', async () => {
    await fixture(async fx => {
        fs.writeFileSync(path.join(fx.tap, 'Casks/cloutdock.rb'), 'cask "cloutdock" do\n  version "0.1.0"\nend\n');
        git(fx.tap, ['add', '.']); git(fx.tap, ['commit', '-m', `Update CloutDock cask to v${VERSION}`]);
        const head = git(fx.tap, ['rev-parse', 'HEAD']), remote = git(fx.origin, ['rev-parse', 'main']);
        await assert.rejects(fx.publish({ dryRun: true }), /pending publication does not match/);
        await assert.rejects(fx.publish(), /pending publication does not match/);
        assert.equal(git(fx.tap, ['rev-parse', 'HEAD']), head);
        assert.equal(git(fx.origin, ['rev-parse', 'main']), remote);
        assert.equal(git(fx.tap, ['status', '--porcelain']), '');
    });
});

test('fast-forward-only refresh includes unrelated remote work and refuses a cask downgrade', async () => {
    await fixture(async fx => {
        const remoteWork = path.join(fx.directory, 'remote-work');
        git(fx.directory, ['clone', fx.origin, remoteWork]);
        git(remoteWork, ['config', 'user.name', 'Remote fixture']); git(remoteWork, ['config', 'user.email', 'remote@example.invalid']);
        git(remoteWork, ['config', 'commit.gpgsign', 'false']);
        git(remoteWork, ['config', 'core.hooksPath', path.join(fx.directory, 'empty-hooks')]);
        fs.writeFileSync(path.join(remoteWork, 'remote-note.txt'), 'Retain the remote update.\n');
        git(remoteWork, ['add', '.']); git(remoteWork, ['commit', '-m', 'Unrelated remote update']); git(remoteWork, ['push', 'origin', 'main']);
        await fx.publish();
        assert.equal(fs.readFileSync(path.join(fx.tap, 'remote-note.txt'), 'utf8'), 'Retain the remote update.\n');
        const cask = path.join(fx.tap, 'Casks/cloutdock.rb');
        fs.writeFileSync(cask, fs.readFileSync(cask, 'utf8').replace('version "0.1.0"', 'version "2.0.0"'));
        git(fx.tap, ['add', '.']); git(fx.tap, ['commit', '-m', 'Existing newer cask']); git(fx.tap, ['push', fx.origin, 'HEAD:main']);
        git(fx.tap, ['update-ref', 'refs/remotes/origin/main', 'HEAD']);
        await assert.rejects(fx.publish(), /Refusing to downgrade/);
        assert.match(fs.readFileSync(cask, 'utf8'), /version "2.0.0"/);
    });
});

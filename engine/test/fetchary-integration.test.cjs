'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const path = require('node:path');
const os = require('node:os');
const { createRequire } = require('node:module');
const { runOperation } = require('../bridge.cjs');

const engineDirectory = path.resolve(__dirname, '..');
const projectDirectory = path.resolve(engineDirectory, '..');
const rootManifest = require(path.join(projectDirectory, 'package.json'));
const configuredVersion = rootManifest.dependencies?.fetchary;
const rootRequire = createRequire(path.join(projectDirectory, 'package.json'));
const workerRequire = createRequire(path.join(engineDirectory, 'worker.cjs'));
const account = { id: 'integration-fixture', platform: 'linkedin',
  url: 'https://www.linkedin.com/in/integration-fixture', useSession: true };

let fetcharyEntry, fetchary, installedManifest;
try {
  fetcharyEntry = rootRequire.resolve('fetchary');
} catch (error) {
  // A checkout's pure tests also run before dependencies are installed. A
  // partially installed/broken package must fail instead of silently skipping.
  if (error.code !== 'MODULE_NOT_FOUND') throw error;
}
if (fetcharyEntry) {
  installedManifest = require(path.join(path.dirname(fetcharyEntry), '..', 'package.json'));
  fetchary = require(fetcharyEntry);
}
const integrationOptions = { skip: fetchary ? false : 'Fetchary is not installed at the project root; run npm ci to run the integration checks.' };

async function fixture(t) {
  const sessionDir = await fs.mkdtemp(path.join(os.tmpdir(), 'cloutdock-fetchary-integration-'));
  t.after(() => fs.rm(sessionDir, { recursive: true, force: true }));
  await fs.chmod(sessionDir, 0o700);
  const filename = path.join(sessionDir, `cloutdock-${account.id}.json`);
  const session = { version: 1, origin: 'https://www.linkedin.com', savedAt: new Date().toISOString(), cookies: [
    { name: 'li_at', value: 'old-fixture-token', domain: 'www.linkedin.com', hostOnly: true, path: '/', secure: true, httpOnly: true, expires: -1 },
    { name: 'liap', value: 'false', domain: 'www.linkedin.com', hostOnly: true, path: '/', secure: true, expires: -1 },
    { name: 'bcookie', value: 'fixture-routing', domain: 'www.linkedin.com', hostOnly: true, path: '/', secure: true, expires: -1 },
  ] };
  await fs.writeFile(filename, `${JSON.stringify(session, null, 2)}\n`, { mode: 0o600 });
  const bytes = await fs.readFile(filename), stat = await fs.stat(filename);
  return { request: { account, sessionDir }, async assertUnchanged() {
    assert.deepEqual(await fs.readFile(filename), bytes);
    const after = await fs.stat(filename);
    assert.equal(after.mtimeMs, stat.mtimeMs);
    assert.equal(after.mode & 0o777, 0o600);
  } };
}

function tokens(header) { return String(header ?? '').split('; ').filter(Boolean).sort(); }

function redirect(location, updates = []) {
  const headers = new Headers({ location, 'content-type': 'text/html' });
  for (const update of updates) headers.append('set-cookie', update);
  return new Response('', { status: 302, headers });
}

function page(html) { return new Response(html, { headers: { 'content-type': 'text/html' } }); }

async function extractThroughBridge(request, transport) {
  assert.equal(installedManifest.version, configuredVersion);
  return runOperation('fetch', request, {
    // The obsolete app-specific transport must not be used. The injected API
    // below supplies only hermetic network fixtures to the real upstream API.
    createSessionFetch() { assert.fail('CloutDock must use Fetchary response-cookie handling directly'); },
    api: { extractSocialInsights(url, options) {
      assert.equal(Object.hasOwn(options, 'fetch'), false, 'the bridge must not replace the upstream transport');
      assert.equal(options.mode, 'auto');
      assert.equal(options.insecure, false);
      assert.equal(options.session, `cloutdock-${account.id}`);
      assert.equal(options.sessionDir, request.sessionDir);
      return fetchary.extractSocialInsights(url, { ...options,
        // Every DNS lookup and HTTP request is injected. No sockets, browser,
        // user cookies or live LinkedIn account are involved in this check.
        lookup: async host => {
          assert.equal(host, 'www.linkedin.com');
          return [{ address: '93.184.216.34', family: 4 }];
        },
        fetch: async (target, settings) => {
          assert.equal(new URL(target).hostname, 'www.linkedin.com');
          assert.equal(settings.redirect, 'manual');
          return transport(target, settings);
        },
        launchBrowser: async () => assert.fail('the HTTP fixtures must not launch a browser'),
      });
    } },
  });
}

test('one root manifest and lockfile pin the same exact registry Fetchary release', async () => {
  const lock = JSON.parse(await fs.readFile(path.join(projectDirectory, 'package-lock.json'), 'utf8'));
  assert.match(configuredVersion, /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/);
  assert.equal(rootManifest.allowScripts?.[`fetchary@${configuredVersion}`], true, 'the exact configured Fetchary postinstall approval must move with the dependency');
  assert.equal(lock.packages[''].name, rootManifest.name);
  assert.equal(lock.packages[''].version, rootManifest.version);
  assert.equal(lock.packages[''].dependencies.fetchary, configuredVersion);
  assert.equal(lock.packages['node_modules/fetchary'].version, configuredVersion);
  assert.equal(lock.packages['node_modules/fetchary'].resolved, `https://registry.npmjs.org/fetchary/-/fetchary-${configuredVersion}.tgz`);
  assert.match(lock.packages['node_modules/fetchary'].integrity, /^sha512-/);
  if (installedManifest) assert.equal(installedManifest.version, configuredVersion);
  for (const obsolete of ['package.json', 'package-lock.json']) {
    await assert.rejects(fs.access(path.join(engineDirectory, obsolete)), { code: 'ENOENT' });
  }
});

test('the source worker resolves the root Fetchary installation without a nested dependency shadow', integrationOptions, async () => {
  const fromRoot = await fs.realpath(fetcharyEntry);
  const fromWorker = await fs.realpath(workerRequire.resolve('fetchary'));
  assert.equal(fromWorker, fromRoot, 'engine/node_modules must not override the root Fetchary dependency');
  const installation = await fs.realpath(path.join(projectDirectory, 'node_modules', 'fetchary'));
  const relative = path.relative(installation, fromWorker);
  assert.ok(relative && !relative.startsWith('..') && !path.isAbsolute(relative));
});

test('the configured Fetchary release rotates saved LinkedIn cookies before redirecting and preserves the session file', integrationOptions, async t => {
  const session = await fixture(t), observed = [];
  for (let extraction = 0; extraction < 2; extraction++) {
    let requests = 0;
    const result = await extractThroughBridge(session.request, async (target, settings) => {
      requests++;
      const sent = tokens(settings.headers.cookie);
      observed.push({ target, sent });
      if (target === account.url) {
        assert.deepEqual(sent, ['bcookie=fixture-routing', 'li_at=old-fixture-token', 'liap=false']);
        return redirect(`${account.url}?refreshed=1`, [
          'li_at=new-fixture-token; Domain=.www.linkedin.com; Path=/; Secure; HttpOnly',
          'liap=true; Domain=www.linkedin.com; Path=/; Secure',
        ]);
      }
      assert.equal(target, `${account.url}?refreshed=1`);
      assert.deepEqual(sent, ['bcookie=fixture-routing', 'li_at=new-fixture-token', 'liap=true']);
      return page(`<html><head><link rel="canonical" href="${account.url}"></head><body><h3 class="top-card-layout__first-subline">4,331 followers</h3></body></html>`);
    });
    assert.equal(requests, 2, 'one redirect must converge on the profile');
    assert.equal(result.status, 'available');
    assert.equal(result.reason, null);
    assert.equal(result.count, 4331);
    assert.equal(result.source, 'followerCount');
    assert.equal(JSON.stringify(result).includes('fixture-token'), false);
    await session.assertUnchanged();
  }
  assert.equal(observed.length, 4, 'independent extractions reload the saved snapshot rather than sharing mutations');
});

test('the configured Fetchary release deletes authentication across redirects and stops before following a login wall', integrationOptions, async t => {
  const session = await fixture(t), observed = [];
  const cleared = `${account.url}?cleared=1`, stillCleared = `${account.url}?cleared=2`;
  const login = 'https://www.linkedin.com/login';
  const result = await extractThroughBridge(session.request, async (target, settings) => {
    const sent = tokens(settings.headers.cookie);
    observed.push({ target, sent });
    if (target === account.url) {
      assert.ok(sent.includes('li_at=old-fixture-token'));
      return redirect(cleared, [
        // LinkedIn uses a placeholder that is not a valid stored cookie value.
        // Max-Age=0 must still delete its identity before value validation.
        'li_at=delete me; Domain=www.linkedin.com; Path=/; Secure; Max-Age=0',
        'liap=delete me; Domain=.www.linkedin.com; Path=/; Secure; Max-Age=0',
      ]);
    }
    assert.deepEqual(sent, ['bcookie=fixture-routing'], 'deleted authentication must remain absent on every later hop');
    if (target === cleared) return redirect(stillCleared);
    assert.equal(target, stillCleared, 'Fetchary must detect the login redirect before requesting the login page');
    return redirect(login);
  });
  assert.deepEqual(observed.map(item => item.target), [account.url, cleared, stillCleared]);
  assert.equal(result.status, 'login_required');
  assert.equal(result.reason, 'login_required');
  assert.equal(result.count, null);
  assert.equal(JSON.stringify(result).includes('fixture-token'), false);
  await session.assertUnchanged();
});

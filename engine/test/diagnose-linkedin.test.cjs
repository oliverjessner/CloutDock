'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { mkdtemp, readFile, rm } = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const diagnosticsChannel = require('node:diagnostics_channel');
const { sanitizedErrorChain, readAccount, diagnose } = require('../diagnose-linkedin.cjs');

const request = { account: { id: 'linkedin-example', platform: 'linkedin', url: 'https://www.linkedin.com/in/example', useSession: true }, sessionDir: '/private/example/sessions' };

test('diagnostic errors retain status and network codes without copying secrets', () => {
  const error = { name: 'FetcharyBrowserError', phase: 'resource', message: 'secret body', url: 'https://secret',
    cause: { name: 'FetcharyFetchError', status: 999, code: 'ECONNRESET', headers: { cookie: 'secret' }, stack: 'secret' } };
  assert.deepEqual(sanitizedErrorChain(error), [
    { name: 'FetcharyBrowserError', phase: 'resource' },
    { name: 'FetcharyFetchError', status: 999, code: 'ECONNRESET' },
  ]);
  assert.equal(JSON.stringify(sanitizedErrorChain(error)).includes('secret'), false);
  assert.deepEqual(sanitizedErrorChain({ name: 'secret', phase: 'secret', code: 'secret', status: 'secret' }), [{ name: 'OtherError' }]);
  for (const phase of ['launch', 'navigation', 'resource', 'post-load-wait', 'snapshot', 'cookies', 'login']) {
    assert.deepEqual(sanitizedErrorChain({ name: 'FetcharyBrowserError', phase, message: 'secret' }), [{ name: 'FetcharyBrowserError', phase }]);
  }
});

test('diagnostic error causes are bounded and tolerate cycles', () => {
  const error = new Error('secret'); error.cause = error;
  assert.deepEqual(sanitizedErrorChain(error), [{ name: 'Error' }]);
  let chain;
  for (let i = 0; i < 10; i++) chain = { name: 'Error', cause: chain };
  assert.equal(sanitizedErrorChain(chain).length, 5);
});

test('a diagnostic makes one normal session fetch and does not expose identity or parser fields', async () => {
  const snapshot = structuredClone(request), calls = [];
  const result = await diagnose(request, { api: { extractSocialInsights: async (url, options) => {
    calls.push({ url, options });
    return { data: { platform: 'linkedin', kind: 'profile', metrics: { followers: 4331 }, status: 'available',
      sources: { followers: { field: 'secret upstream value', approximate: false } } } };
  } } });
  assert.equal(calls.length, 1);
  assert.equal(calls[0].url, request.account.url);
  assert.equal(calls[0].options.session, 'cloutdock-linkedin-example');
  assert.equal(calls[0].options.sessionDir, request.sessionDir);
  assert.equal(calls[0].options.insecure, false);
  assert.equal(calls[0].options.cacheTtlMs, 0);
  assert.deepEqual(result.result, { status: 'available', reason: null, count: 4331, approximate: false });
  assert.deepEqual(result.errors, []);
  assert.equal(result.useSession, true);
  for (const secret of ['secret', request.account.id, request.account.url, request.sessionDir]) assert.equal(JSON.stringify(result).includes(secret), false);
  assert.deepEqual(request, snapshot);
});

test('a failed diagnostic reports the sanitized cause once without retrying LinkedIn', async () => {
  let calls = 0;
  const result = await diagnose(request, { api: { extractSocialInsights: async () => {
    calls++;
    throw { name: 'FetcharyFetchError', status: 999, message: 'secret cookie' };
  } } });
  assert.equal(calls, 1);
  assert.deepEqual(result.result, { status: 'blocked', reason: 'blocked', count: null, approximate: null });
  assert.deepEqual(result.errors, [{ name: 'FetcharyFetchError', status: 999 }]);
  assert.equal(JSON.stringify(result).includes('secret'), false);
});

test('diagnostic version 2 exposes a redirect limit and response categories without raw error text', async () => {
  const channel = diagnosticsChannel.channel('http.client.response.finish');
  const subscribedBefore = channel.hasSubscribers;
  const result = await diagnose(request, { api: { extractSocialInsights: async () => {
    channel.publish({ request: { path: '/in/secret-person?token=secret', getHeader: name => ({ host: 'www.linkedin.com', cookie: 'li_at=secret' })[name] },
      response: { statusCode: 302, headers: { location: '/authwall?secret', 'set-cookie': ['lidc=secret; Secure'] } } });
    throw { name: 'FetcharyFetchError', message: 'could not fetch https://secret.example?token=secret: too many redirects', cause: new Error('too many redirects') };
  } } });
  assert.equal(result.diagnosticVersion, 2);
  assert.deepEqual(result.errors, [{ name: 'FetcharyFetchError' }, { name: 'Error', detail: 'redirect_limit' }]);
  assert.deepEqual(result.http, { responses: [{ route: 'profile', status: 302, sessionCookieSent: true, redirectTo: 'authwall', cookieUpdates: ['lidc'] }], truncated: false });
  assert.equal(JSON.stringify(result).includes('secret'), false);
  assert.equal(channel.hasSubscribers, subscribedBefore);
});

test('diagnostic subscriptions are removed when request validation fails', async () => {
  const channel = diagnosticsChannel.channel('http.client.response.finish');
  const subscribedBefore = channel.hasSubscribers;
  await assert.rejects(diagnose({ ...request, account: { ...request.account, url: 'https://secret.example' } }), { code: 'invalid_url' });
  assert.equal(channel.hasSubscribers, subscribedBefore);
});

test('diagnostic account selection opens the existing database read-only', async t => {
  const { DatabaseSync } = require('node:sqlite');
  const directory = await mkdtemp(path.join(os.tmpdir(), 'cloutdock-diagnostic-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  const filename = path.join(directory, 'cloutdock.sqlite');
  const database = new DatabaseSync(filename);
  try {
    database.exec("PRAGMA application_id = 1129071700; CREATE TABLE accounts(id TEXT, platform TEXT, url TEXT, use_session INTEGER, enabled INTEGER);");
    database.prepare('INSERT INTO accounts VALUES (?, ?, ?, ?, ?)').run(request.account.id, 'linkedin', request.account.url, 1, 1);
    database.prepare('INSERT INTO accounts VALUES (?, ?, ?, ?, ?)').run('other', 'github', 'https://github.com/example', 0, 1);
  } finally { database.close(); }
  const before = await readFile(filename);
  assert.deepEqual(readAccount(directory), { account: request.account, sessionDir: path.join(directory, 'sessions') });
  assert.throws(() => readAccount(directory, 'other'), { code: 'diagnostic_account_selection' });
  assert.deepEqual(await readFile(filename), before);
  const absentDirectory = path.join(directory, 'missing');
  assert.throws(() => readAccount(absentDirectory), { code: 'diagnostic_database_unavailable' });
});

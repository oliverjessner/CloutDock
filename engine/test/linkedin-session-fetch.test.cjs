'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { createLinkedInSessionFetch } = require('../linkedin-session-fetch.cjs');
const { runOperation } = require('../bridge.cjs');

const profile = 'https://www.linkedin.com/in/example';
const sessionOptions = { url: profile, session: 'cloutdock-example', sessionDir: '/private/example/sessions' };
const account = { id: 'example', platform: 'linkedin', url: profile, useSession: true };
const saved = () => ({ origin: 'https://www.linkedin.com', cookies: [
  { name: 'li_at', value: 'old-token', domain: 'www.linkedin.com', hostOnly: true, path: '/', secure: true, httpOnly: true, expires: null },
] });
const response = (url, status = 200, updates = [], body = Buffer.from('profile bytes')) => {
  const headers = new Headers({ 'content-type': 'text/html' });
  for (const value of updates) headers.append('set-cookie', value);
  return { url, status, headers, body };
};

test('a LinkedIn redirect uses updated cookies with the existing guarded native transport', async () => {
  const calls = [], original = saved(), before = structuredClone(original);
  const fetch = await createLinkedInSessionFetch(sessionOptions, {
    readSession: async (name, options) => {
      assert.equal(name, sessionOptions.session); assert.equal(options.sessionDir, sessionOptions.sessionDir);
      return original;
    },
    readResource: async (url, options, maxBytes) => {
      calls.push({ url, options });
      assert.equal(options.fetch, undefined); assert.equal(options.followRedirects, false);
      assert.equal(options.insecure, false); assert.equal(options.allowPrivateNetwork, false);
      assert.equal(options.timeout, 30_000); assert.equal(options.maxResponseBytes, 45 * 1024 * 1024); assert.equal(maxBytes, options.maxResponseBytes);
      return calls.length === 1
        ? response(url, 302, ['li_at=new-token; Path=/; Secure; HttpOnly', 'liap=true; Domain=.linkedin.com; Path=/; Secure'])
        : response(url);
    },
  });
  const options = { headers: { cookie: 'li_at=old-token', 'user-agent': 'fetchary/2.0' } };
  assert.equal((await fetch(profile, options)).status, 302);
  const result = await fetch(profile, options);
  assert.match(calls[0].options.headers.cookie, /li_at=old-token/);
  assert.match(calls[1].options.headers.cookie, /li_at=new-token/);
  assert.doesNotMatch(calls[1].options.headers.cookie, /old-token/);
  assert.match(calls[1].options.headers.cookie, /liap=true/);
  assert.equal(Buffer.from(await result.arrayBuffer()).toString(), 'profile bytes');
  assert.equal(options.headers.cookie, 'li_at=old-token');
  assert.deepEqual(original, before);
});

test('explicit authentication-cookie deletion ends the loop with login_required', async () => {
  let requests = 0;
  const createSessionFetch = options => createLinkedInSessionFetch(options, {
    readSession: async () => saved(),
    readResource: async url => { requests++; return response(url, 302, ['li_at=; Path=/; Secure; Max-Age=0']); },
  });
  const result = await runOperation('fetch', { account, sessionDir: sessionOptions.sessionDir }, {
    createSessionFetch,
    api: { extractSocialInsights: async (url, options) => options.fetch(url, { headers: { cookie: 'li_at=old-token' } }) },
  });
  assert.equal(requests, 1);
  assert.equal(result.status, 'login_required'); assert.equal(result.reason, 'login_required'); assert.equal(result.count, null);
  assert.equal(JSON.stringify(result).includes('old-token'), false);
});

test('session fetch does not forward credentials to other hosts or cleartext requests', async () => {
  const calls = [];
  const fetch = await createLinkedInSessionFetch(sessionOptions, { readSession: async () => saved(),
    readResource: async (url, options) => { calls.push(options); return response(url); } });
  for (const target of ['https://www.linkedin.com.attacker.example/in/example', 'https://linkedin.com/in/example',
    'https://other.www.linkedin.com/in/example', 'http://www.linkedin.com/in/example', 'https://www.linkedin.com:8443/in/example']) {
    await fetch(target, { headers: { cookie: 'li_at=old-token' } });
    assert.equal(calls.at(-1).headers.cookie, undefined, target);
  }
});

test('browser-managed cookies survive while updated server cookies replace stale snapshot values', async () => {
  const calls = [];
  const fetch = await createLinkedInSessionFetch(sessionOptions, { readSession: async () => saved(),
    readResource: async (url, options) => {
      calls.push(options.headers.cookie);
      return response(url, calls.length === 1 ? 302 : 200, calls.length === 1 ? ['li_at=new-token; Path=/; Secure'] : []);
    } });
  await fetch(profile, { headers: { cookie: 'li_at=old-token; browser_csrf=javascript-value' } });
  await fetch(profile, { headers: { cookie: 'li_at=old-token; browser_csrf=javascript-value' } });
  assert.match(calls[0], /browser_csrf=javascript-value/);
  assert.match(calls[1], /browser_csrf=javascript-value/);
  assert.match(calls[1], /li_at=new-token/);
  assert.doesNotMatch(calls[1], /old-token/);
});

test('guarded transport preserves methods, body bytes, HTTP999 and the decoded response slice', async () => {
  const controller = new AbortController();
  const body = Buffer.from([0, 1, 255]), backing = Buffer.from('prefixBODYsuffix');
  const fetch = await createLinkedInSessionFetch({ ...sessionOptions, signal: controller.signal }, {
    readSession: async () => saved(), readResource: async (url, options) => {
      assert.equal(options.method, 'POST'); assert.equal(options.body, body); assert.equal(options.signal, controller.signal);
      assert.equal(options.headers['x-csrf-token'], 'token');
      return response(url, 999, [], backing.subarray(6, 10));
    },
  });
  const result = await fetch(profile, { method: 'POST', body, headers: { 'x-csrf-token': 'token' } });
  assert.equal(result.status, 999);
  assert.equal(Buffer.from(await result.arrayBuffer()).toString(), 'BODY');
});

test('session fetch propagates cancellation and guard failures without an automatic retry', async () => {
  const controller = new AbortController(); let requests = 0;
  const fetch = await createLinkedInSessionFetch({ ...sessionOptions, signal: controller.signal }, {
    readSession: async () => saved(), readResource: async () => { requests++; throw Object.assign(new Error('private target rejected'), { name: 'FetcharyValidationError' }); },
  });
  await assert.rejects(fetch(profile), { name: 'FetcharyValidationError' });
  assert.equal(requests, 1);
  controller.abort(new Error('cancelled'));
  await assert.rejects(fetch(profile), /cancelled/);
  assert.equal(requests, 1);
});

test('the compatibility adapter is enabled only for LinkedIn fetches with an opted-in session', async () => {
  const calls = [], marker = () => {};
  const createSessionFetch = async options => { calls.push(options); return marker; };
  const api = { extractSocialInsights: async (url, options) => {
    assert.equal(options.fetch, marker); assert.equal(options.session, 'cloutdock-example');
    return { data: { platform: 'linkedin', kind: 'profile', metrics: { followers: 42 }, status: 'available', sources: {} } };
  } };
  const result = await runOperation('fetch', { account, sessionDir: sessionOptions.sessionDir }, { api, createSessionFetch });
  assert.equal(result.count, 42); assert.equal(calls.length, 1); assert.equal(calls[0].url, profile);
  for (const other of [{ ...account, useSession: false }, { ...account, platform: 'github', url: 'https://github.com/example' }]) {
    await runOperation('fetch', { account: other, sessionDir: sessionOptions.sessionDir }, { createSessionFetch,
      api: { extractSocialInsights: async (url, options) => { assert.equal('fetch' in options, false); return {}; } } });
  }
  assert.equal(calls.length, 1);
});

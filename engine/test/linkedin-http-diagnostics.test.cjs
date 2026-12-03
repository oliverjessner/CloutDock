'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { startLinkedInHttpTrace } = require('../linkedin-http-diagnostics.cjs');

function fixture() {
  const listeners = new Set();
  const channels = {
    subscribe(name, listener) { assert.equal(name, 'http.client.response.finish'); listeners.add(listener); },
    unsubscribe(name, listener) { assert.equal(name, 'http.client.response.finish'); listeners.delete(listener); },
  };
  return { trace: startLinkedInHttpTrace(channels), listeners,
    publish(event) { for (const listener of listeners) listener(event); } };
}

function response({ host = 'www.linkedin.com', path = '/in/secret-person?token=secret', cookie = 'li_at=secret',
  status = 302, location = '/checkpoint/secret?token=secret', updates = ['lidc=secret; Path=/; Secure', 'secret-cookie=secret'] } = {}) {
  return { request: { path, getHeader: name => ({ host, cookie })[name] },
    response: { statusCode: status, headers: { location, 'set-cookie': updates } } };
}

test('HTTP diagnostics retain redirect categories and known cookie names without personal data', () => {
  const { trace, publish } = fixture();
  const event = response();
  const before = JSON.stringify(event);
  publish(event);
  assert.deepEqual(trace.snapshot(), { responses: [{ route: 'profile', status: 302, sessionCookieSent: true,
    redirectTo: 'checkpoint', cookieUpdates: ['lidc'] }], truncated: false });
  assert.equal(JSON.stringify(event), before);
  assert.equal(JSON.stringify(trace.snapshot()).includes('secret'), false);
  trace.stop();
});

test('HTTP diagnostics distinguish login walls, feeds and external redirects without retaining URLs', () => {
  const { trace, publish } = fixture();
  for (const [path, location, from, to] of [
    ['/in/secret', '/login?token=secret', 'profile', 'login'],
    ['/company/secret', '/uas/login?token=secret', 'profile', 'login'],
    ['/authwall?token=secret', '/feed/', 'authwall', 'feed'],
    ['/feed', '/', 'feed', 'home'],
    ['/other-secret', 'https://secret.example/path?secret', 'other', 'external'],
    ['/checkpoint/secret', '/authwall?secret', 'checkpoint', 'authwall'],
  ]) {
    publish(response({ path, location, cookie: 'JSESSIONID=secret', updates: [] }));
    const entry = trace.snapshot().responses.at(-1);
    assert.equal(entry.route, from); assert.equal(entry.redirectTo, to); assert.equal(entry.sessionCookieSent, false);
  }
  assert.equal(JSON.stringify(trace.snapshot()).includes('secret'), false);
  trace.stop();
});

test('unrelated hosts and malformed diagnostic events are ignored without interrupting capture', () => {
  const { trace, publish } = fixture();
  for (const event of [undefined, null, {}, { request: { getHeader() { throw new Error('secret'); } } },
    response({ host: 'www.linkedin.com.secret.example' }), response({ host: 'secret.example' }), response({ status: 'secret' })]) {
    assert.doesNotThrow(() => publish(event));
  }
  assert.deepEqual(trace.snapshot(), { responses: [], truncated: false });
  trace.stop();
});

test('HTTP diagnostics are bounded and unsubscribe when stopped', () => {
  const { trace, publish, listeners } = fixture();
  for (let i = 0; i < 40; i++) publish(response());
  assert.equal(trace.snapshot().responses.length, 24);
  assert.equal(trace.snapshot().truncated, true);
  const snapshot = trace.snapshot();
  snapshot.responses[0].cookieUpdates.push('secret');
  assert.equal(JSON.stringify(trace.snapshot()).includes('secret'), false);
  trace.stop(); trace.stop();
  assert.equal(listeners.size, 0);
  publish(response());
  assert.equal(trace.snapshot().responses.length, 24);
});

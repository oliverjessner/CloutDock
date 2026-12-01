'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const { isMetaTelemetry, guardMetaTelemetry } = require('../meta-browser.cjs');

function request(url, changes = {}) {
  const value = { url: () => url, method: () => 'POST', isNavigationRequest: () => false,
    isInterceptResolutionHandled: () => false, aborts: 0,
    abort() { this.aborts++; return Promise.resolve(); }, ...changes };
  return value;
}

test('only exact verified HTTPS Meta analytics POST subresources are omitted', () => {
  for (const url of ['https://www.instagram.com/ajax/bz', 'https://instagram.com/ajax/bz/', 'https://www.instagram.com/ajax/bz?diagnostic=1',
    'https://www.threads.com/ajax/bz', 'https://www.threads.com/ajax/bz/?diagnostic=1']) {
    assert.equal(isMetaTelemetry(request(url)), true, url);
  }
  for (const url of ['http://www.instagram.com/ajax/bz', 'https://instagram.com.attacker.invalid/ajax/bz',
    'https://www.instagram.com:444/ajax/bz', 'https://user:password@www.instagram.com/ajax/bz',
    'https://example.com/ajax/bz', 'https://www.instagram.com/api/graphql',
    'https://www.instagram.com/ajax/bz/another', 'https://www.instagram.com/ajax%2fbz',
    'https://www.instagram.com/logging_client_events', 'https://www.instagram.com/oliverjessner',
    'http://www.threads.com/ajax/bz', 'https://www.threads.com.attacker.invalid/ajax/bz',
    'https://www.threads.com:444/ajax/bz', 'https://user:password@www.threads.com/ajax/bz',
    'https://www.threads.com/api/graphql', 'https://www.threads.com/@example',
    'https://www.threads.com/ajax/bz/another', 'https://www.threads.com/ajax%2fbz',
    'https://unverified.example/ajax/bz', 'https://threads.net/ajax/bz']) {
    assert.equal(isMetaTelemetry(request(url)), false, url);
  }
  for(const host of ['www.instagram.com','www.threads.com']) {
    assert.equal(isMetaTelemetry(request(`https://${host}/ajax/bz`, { method: () => 'GET' })), false);
    assert.equal(isMetaTelemetry(request(`https://${host}/ajax/bz`, { isNavigationRequest: () => true })), false);
  }
});

test('guard aborts analytics and leaves profile/API request handlers and receivers intact', async () => {
  const page = new EventEmitter();
  const context = { async newPage() { assert.equal(this, context); return page; } };
  const browser = { async createBrowserContext(options) { assert.equal(this, browser); assert.deepEqual(options, { isolated: true }); return context; } };
  assert.equal(guardMetaTelemetry(browser), browser);
  const guarded = await (await browser.createBrowserContext({ isolated: true })).newPage();
  const received = [];
  function listener(value, extra) { assert.equal(this, page); received.push([value, extra]); }
  assert.equal(guarded.on('request', listener), page);
  const telemetry = request('https://www.instagram.com/ajax/bz');
  guarded.emit('request', telemetry);
  assert.equal(telemetry.aborts, 1);
  assert.deepEqual(received, []);
  const api = request('https://www.instagram.com/api/graphql');
  guarded.emit('request', api, 'unchanged');
  assert.deepEqual(received, [[api, 'unchanged']]);
  assert.equal(api.aborts, 0);
  guarded.off('request', listener);
  guarded.emit('request', api);
  assert.equal(received.length, 1);
  assert.equal(guarded.listenerCount('request'), 0);
});

test('guard is idempotent, preserves other events and honors prior interception ownership', async () => {
  const page = new EventEmitter();
  const browser = { async newPage() { return page; } };
  guardMetaTelemetry(browser); guardMetaTelemetry(browser);
  const guarded = await browser.newPage();
  let called = 0;
  function handler() { called++; }
  guarded.on('request', handler);
  const resolved = request('https://www.instagram.com/ajax/bz', { isInterceptResolutionHandled: () => true });
  guarded.emit('request', resolved);
  assert.equal(resolved.aborts, 0);
  assert.equal(called, 0);
  guarded.removeListener('request', handler);
  guarded.on('close', handler);
  guarded.emit('close');
  assert.equal(called, 1);
  assert.equal(guarded.listenerCount('request'), 0);
});

test('Threads analytics do not reach capture handlers while profile and GraphQL requests remain intact',async()=>{
  const page=new EventEmitter();
  const browser={async newPage(){return page;}};
  guardMetaTelemetry(browser);
  const guarded=await browser.newPage();
  const received=[];
  function handler(value){received.push(value);}
  guarded.on('request',handler);
  const analytics=request('https://www.threads.com/ajax/bz');
  guarded.emit('request',analytics);
  assert.equal(analytics.aborts,1);assert.deepEqual(received,[]);
  for(const url of ['https://www.threads.com/@example','https://www.threads.com/api/graphql']){
    const value=request(url);
    guarded.emit('request',value);
    assert.equal(value.aborts,0);assert.equal(received.at(-1),value);
  }
  guarded.removeListener('request',handler);
  assert.equal(guarded.listenerCount('request'),0);
});

test('worker retains cleanup ownership if adaptation fails and leaves visible login unchanged', async () => {
  const { makeBrowserOwner } = require('../worker.cjs');
  let closed = 0;
  const originalNewPage = async () => new EventEmitter();
  const browser = Object.freeze({ newPage: originalNewPage, close: async () => { closed++; } });
  const extraction = makeBrowserOwner({ launch: async () => browser });
  await assert.rejects(extraction.launchBrowser({ headless: true }), TypeError);
  await extraction.close();
  assert.equal(closed, 1, 'an adaptation failure must not abandon the launched browser');
  const login = makeBrowserOwner({ launch: async () => browser });
  assert.equal(await login.launchBrowser({ headless: false }), browser);
  assert.equal(browser.newPage, originalNewPage);
  await login.close();
  assert.equal(closed, 2);
});

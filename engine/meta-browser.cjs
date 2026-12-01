'use strict';

// Fetchary 98b7fbe's guarded transport requires the exact bytes of every
// intercepted upload. Instagram/Threads optional multipart analytics at /ajax/bz can
// omit those bytes from CDP, causing an otherwise readable capture to fail.
// Do not forward that telemetry. Profile/API/document requests retain Fetchary's
// complete interception, DNS, redirect and TLS validation unchanged.
const guardedPages = new WeakSet();
const guardedContexts = new WeakSet();
const guardedBrowsers = new WeakSet();

function isMetaTelemetry(request) {
  try {
    if (request.isNavigationRequest() || request.method() !== 'POST') return false;
    const url = new URL(request.url());
    return url.protocol === 'https:'
      && !url.username && !url.password && !url.port
      && ['instagram.com', 'www.instagram.com', 'www.threads.com'].includes(url.hostname)
      && /^\/ajax\/bz\/?$/.test(url.pathname);
  } catch { return false; }
}

function guardPage(page) {
  if (!page || guardedPages.has(page) || typeof page.on !== 'function') return page;
  guardedPages.add(page);
  const wrappers = new WeakMap();
  const filtered = listener => {
    let wrapped = wrappers.get(listener);
    if (!wrapped) {
      wrapped = function(request, ...args) {
        if (!isMetaTelemetry(request)) return Reflect.apply(listener, this, [request, ...args]);
        // A previous listener may already have resolved this request. Preserve
        // Puppeteer's interception ownership rather than resolving it twice.
        if (request.isInterceptResolutionHandled?.()) return;
        try { Promise.resolve(request.abort()).catch(() => {}); } catch {}
      };
      wrappers.set(listener, wrapped);
    }
    return wrapped;
  };
  const on = page.on;
  page.on = function(event, listener, ...args) {
    return Reflect.apply(on, this, [event,
      event === 'request' && typeof listener === 'function' ? filtered(listener) : listener, ...args]);
  };
  for (const method of ['off', 'removeListener']) {
    if (typeof page[method] !== 'function') continue;
    const original = page[method];
    page[method] = function(event, listener, ...args) {
      return Reflect.apply(original, this, [event,
        event === 'request' && typeof listener === 'function' ? wrappers.get(listener) || listener : listener, ...args]);
    };
  }
  return page;
}

function guardContext(context) {
  if (!context || guardedContexts.has(context) || typeof context.newPage !== 'function') return context;
  guardedContexts.add(context);
  const newPage = context.newPage;
  context.newPage = async function(...args) {
    return guardPage(await Reflect.apply(newPage, this, args));
  };
  return context;
}

function guardMetaTelemetry(browser) {
  if (!browser || guardedBrowsers.has(browser)) return browser;
  guardedBrowsers.add(browser);
  if (typeof browser.createBrowserContext === 'function') {
    const create = browser.createBrowserContext;
    browser.createBrowserContext = async function(...args) {
      return guardContext(await Reflect.apply(create, this, args));
    };
  }
  // Fetchary also permits launchers without isolated-context support.
  if (typeof browser.newPage === 'function') {
    const newPage = browser.newPage;
    browser.newPage = async function(...args) {
      return guardPage(await Reflect.apply(newPage, this, args));
    };
  }
  return browser;
}

module.exports = { isMetaTelemetry, guardMetaTelemetry };

'use strict';

const diagnosticsChannel = require('node:diagnostics_channel');

const CHANNEL = 'http.client.response.finish';
const HOSTS = new Set(['linkedin.com', 'www.linkedin.com']);
const COOKIE_NAMES = new Set(['li_at', 'liap', 'JSESSIONID', 'lidc', 'bcookie', 'bscookie', 'fptctx2']);
const REDIRECTS = new Set([301, 302, 303, 307, 308]);

function route(url) {
  if (!['http:', 'https:'].includes(url.protocol) || !HOSTS.has(url.hostname)) return 'external';
  const pathname = url.pathname;
  if (/^\/(?:in|company|school|showcase)\//.test(pathname)) return 'profile';
  if (/^\/(?:login|uas\/(?:login|authenticate))(?:\/|$)/.test(pathname)) return 'login';
  if (/^\/checkpoint(?:\/|$)/.test(pathname)) return 'checkpoint';
  if (/^\/authwall(?:\/|$)/.test(pathname)) return 'authwall';
  if (/^\/feed(?:\/|$)/.test(pathname)) return 'feed';
  return pathname === '/' ? 'home' : 'other';
}

// Observe the original Node HTTP transport. Do not wrap requests or change
// redirects, headers, TLS, cookies or Fetchary's network validation.
// https://nodejs.org/api/diagnostics_channel.html#http
function startLinkedInHttpTrace(channels = diagnosticsChannel) {
  const responses = [];
  let truncated = false, stopped = false;
  const onResponse = message => {
    // A diagnostic subscriber must never interrupt the observed request.
    try {
      const { request, response } = message ?? {};
      const host = request?.getHeader('host');
      if (typeof host !== 'string' || typeof request.path !== 'string') return;
      const url = new URL(request.path, `https://${host}`);
      if (!HOSTS.has(url.hostname) || !['http:', 'https:'].includes(url.protocol)) return;
      const status = response?.statusCode;
      if (!Number.isInteger(status) || !(status >= 100 && status <= 599 || status === 999)) return;
      if (responses.length >= 24) { truncated = true; return; }
      const cookie = request.getHeader('cookie');
      const entry = { route: route(url), status, sessionCookieSent: typeof cookie === 'string' && /(?:^|;\s*)li_at=/.test(cookie) };
      const location = response.headers?.location;
      if (REDIRECTS.has(status) && typeof location === 'string' && location) {
        try { entry.redirectTo = route(new URL(location, url)); }
        catch { entry.redirectTo = 'invalid'; }
      }
      const updates = response.headers?.['set-cookie'];
      if (Array.isArray(updates)) {
        entry.cookieUpdates = [...new Set(updates.slice(0, 100).flatMap(value => {
          const separator = typeof value === 'string' ? value.indexOf('=') : -1;
          const name = separator > 0 ? value.slice(0, separator) : '';
          return COOKIE_NAMES.has(name) ? [name] : [];
        }))].sort();
      }
      responses.push(entry);
    } catch { /* No upstream values are returned on malformed events. */ }
  };
  channels.subscribe(CHANNEL, onResponse);
  return {
    snapshot: () => ({ responses: structuredClone(responses), truncated }),
    stop() {
      if (!stopped) { stopped = true; channels.unsubscribe(CHANNEL, onResponse); }
    },
  };
}

module.exports = { startLinkedInHttpTrace };

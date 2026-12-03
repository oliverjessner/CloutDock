'use strict';

const MAX_COOKIES = 3000;
const MAX_PAIR_LENGTH = 4096;
const MAX_HEADER_LENGTH = 16_384;
const MAX_EXPIRY = 253402300799;
const DOMAINS = new Set(['linkedin.com', 'www.linkedin.com']);
const COOKIE_NAME = /^[!#$%&'*+.^_`|~0-9A-Za-z-]+$/;
const COOKIE_VALUE = /^[\x21\x23-\x2B\x2D-\x3A\x3C-\x5B\x5D-\x7E]*$/;

function parseTarget(value) {
  try {
    const url = new URL(value);
    return url.protocol === 'https:' && url.hostname === 'www.linkedin.com'
      && !url.port && !url.username && !url.password ? url : null;
  } catch { return null; }
}

function validPair(name, value) {
  if (typeof name !== 'string' || typeof value !== 'string' || !COOKIE_NAME.test(name)
      || name.length + value.length > MAX_PAIR_LENGTH || /[\r\n]/.test(name + value) || value === '"') return false;
  const unquoted = value.startsWith('"') && value.endsWith('"') ? value.slice(1, -1) : value;
  return COOKIE_VALUE.test(unquoted);
}

function validCookie(cookie) {
  return cookie && validPair(cookie.name, cookie.value) && DOMAINS.has(cookie.domain)
    && typeof cookie.hostOnly === 'boolean' && typeof cookie.secure === 'boolean'
    && typeof cookie.path === 'string' && cookie.path.startsWith('/') && !/[\x00-\x20\x7F]/.test(cookie.path)
    && (cookie.expires === null || Number.isFinite(cookie.expires) && cookie.expires >= 0 && cookie.expires <= MAX_EXPIRY)
    && (!cookie.name.startsWith('__Secure-') || cookie.secure)
    && (!cookie.name.startsWith('__Host-') || cookie.secure && cookie.hostOnly && cookie.path === '/');
}

function key(cookie) { return JSON.stringify([cookie.name, cookie.domain, cookie.path]); }
function emptyValue(value) { return value === '' || value === '""'; }
function matches(cookie, url) {
  return (cookie.domain === url.hostname || !cookie.hostOnly && url.hostname.endsWith(`.${cookie.domain}`))
    && (!cookie.secure || url.protocol === 'https:')
    && (url.pathname === cookie.path || url.pathname.startsWith(cookie.path)
      && (cookie.path.endsWith('/') || url.pathname[cookie.path.length] === '/'));
}

function defaultPath(url) {
  const lastSlash = url.pathname.lastIndexOf('/');
  return lastSlash <= 0 ? '/' : url.pathname.slice(0, lastSlash);
}

function parseSetCookie(value, responseUrl, nowSeconds) {
  if (typeof value !== 'string' || value.length > MAX_HEADER_LENGTH || /[\r\n\x00]/.test(value)) return null;
  const parts = value.split(';');
  const separator = parts[0].indexOf('=');
  if (separator <= 0) return null;
  const cookie = { name: parts[0].slice(0, separator).trim(), value: parts[0].slice(separator + 1).trim(),
    domain: responseUrl.hostname, hostOnly: true, path: defaultPath(responseUrl), secure: false, expires: null };
  let maxAge, expiry;
  for (const raw of parts.slice(1)) {
    const index = raw.indexOf('=');
    const attribute = (index < 0 ? raw : raw.slice(0, index)).trim().toLowerCase();
    const attributeValue = index < 0 ? '' : raw.slice(index + 1).trim();
    if (attribute === 'partitioned') return null;
    if (attribute === 'domain') {
      const domain = attributeValue.replace(/^\./, '').toLowerCase();
      if (!DOMAINS.has(domain) || !(responseUrl.hostname === domain || responseUrl.hostname.endsWith(`.${domain}`))) return null;
      cookie.domain = domain; cookie.hostOnly = false;
    } else if (attribute === 'path') {
      cookie.path = attributeValue.startsWith('/') ? attributeValue : defaultPath(responseUrl);
    } else if (attribute === 'secure') cookie.secure = true;
    else if (attribute === 'max-age' && /^-?\d+$/.test(attributeValue)) {
      const seconds = Number(attributeValue);
      if (Number.isFinite(seconds)) maxAge = seconds;
    } else if (attribute === 'expires') {
      const timestamp = Date.parse(attributeValue);
      if (Number.isFinite(timestamp)) expiry = Math.max(0, Math.min(MAX_EXPIRY, Math.floor(timestamp / 1000)));
    }
  }
  cookie.expires = maxAge === undefined ? expiry ?? null
    : maxAge <= 0 ? 0 : Math.min(MAX_EXPIRY, nowSeconds + maxAge);
  return validCookie(cookie) ? cookie : null;
}

function createLinkedInCookieState(cookies, profileUrl, { now = () => Date.now() } = {}) {
  const profile = parseTarget(profileUrl);
  if (!profile || !Array.isArray(cookies) || cookies.length > MAX_COOKIES || typeof now !== 'function') {
    throw new Error('Invalid LinkedIn cookie state.');
  }
  const state = new Map();
  const touched = new Map();
  for (const input of cookies) {
    if (!validCookie(input)) continue;
    const cookie = { name: input.name, value: input.value, domain: input.domain, hostOnly: input.hostOnly,
      path: input.path, secure: input.secure, expires: input.expires };
    state.set(key(cookie), cookie);
  }
  const effective = (url, seconds) => [...state.values()].filter(cookie => matches(cookie, url)
    && (cookie.expires === null || cookie.expires > seconds));
  const serialize = cookies => cookies.sort((a, b) => b.path.length - a.path.length)
    .map(cookie => `${cookie.name}=${cookie.value}`);
  return {
    header(url, existingHeader = undefined) {
      const target = parseTarget(url);
      if (!target) return '';
      const current = effective(target, now() / 1000);
      if (typeof existingHeader !== 'string') return serialize(current).join('; ');
      // Chromium may have acquired cookies from JavaScript or other responses.
      // Preserve its valid pairs unless this operation saw a server update for
      // that name at a scope matching the current request.
      const affected = new Set([...touched.values()].filter(cookie => matches(cookie, target)).map(cookie => cookie.name));
      const preserved = [];
      for (const raw of existingHeader.split(';', MAX_COOKIES)) {
        if (/[\r\n\x00]/.test(raw)) continue;
        const separator = raw.indexOf('=');
        if (separator <= 0) continue;
        const name = raw.slice(0, separator).trim(), value = raw.slice(separator + 1).trim();
        if (validPair(name, value) && !affected.has(name)) preserved.push(`${name}=${value}`);
      }
      return preserved.concat(serialize(current.filter(cookie => affected.has(cookie.name)))).join('; ');
    },
    apply(url, headers) {
      const target = parseTarget(url);
      if (!target) return { authInvalidated: false };
      let updates;
      try { updates = headers?.getSetCookie?.(); } catch { return { authInvalidated: false }; }
      if (!Array.isArray(updates)) return { authInvalidated: false };
      const seconds = now() / 1000;
      for (const [identity, cookie] of state) if (cookie.expires !== null && cookie.expires <= seconds) state.delete(identity);
      let relevantAuthDeletion = false;
      for (const value of updates.slice(0, MAX_COOKIES)) {
        const cookie = parseSetCookie(value, target, seconds);
        if (!cookie) continue;
        const identity = key(cookie);
        const expired = cookie.expires !== null && cookie.expires <= seconds;
        const emptyAuth = cookie.name === 'li_at' && emptyValue(cookie.value);
        // A bounded descriptor must accompany every applied change, including
        // deletions, so a later stale header cannot resurrect removed cookies.
        if (!touched.has(identity) && touched.size >= MAX_COOKIES) continue;
        if (!expired && !emptyAuth && !state.has(identity) && state.size >= MAX_COOKIES) continue;
        touched.set(identity, { name: cookie.name, domain: cookie.domain, path: cookie.path,
          hostOnly: cookie.hostOnly, secure: cookie.secure });
        if (expired || emptyAuth) {
          state.delete(identity);
          if (cookie.name === 'li_at' && matches(cookie, profile)) relevantAuthDeletion = true;
        } else state.set(identity, cookie);
      }
      const authInvalidated = relevantAuthDeletion && !effective(profile, seconds)
        .some(cookie => cookie.name === 'li_at' && !emptyValue(cookie.value));
      return { authInvalidated };
    },
  };
}

module.exports = { createLinkedInCookieState };

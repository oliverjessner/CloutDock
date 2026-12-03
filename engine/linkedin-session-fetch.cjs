'use strict';

const path = require('node:path');
const { createLinkedInCookieState } = require('./linkedin-cookie-state.cjs');

const REQUEST_TIMEOUT = 30_000;
const MAX_RESPONSE_BYTES = 45 * 1024 * 1024;

function pinnedRuntime() {
  // Like worker.cjs's browser owner, this adapter targets the exact Fetchary
  // commit in engine/package-lock.json. Reuse its native guarded transport;
  // global fetch would resolve DNS again after the library's address checks.
  const source = path.dirname(require.resolve('fetchary'));
  return {
    readSession: require(path.join(source, 'auth/sessions.js')).readSession,
    readResource: require(path.join(source, 'capture/http.js')).readResource,
  };
}

function invalidSession() {
  const error = new Error('LinkedIn requires a new sign-in.');
  error.name = 'FetcharyFetchError';
  error.status = 401;
  return error;
}

function invalidConfiguration() {
  const error = new Error('Invalid LinkedIn session configuration.');
  error.name = 'FetcharyValidationError';
  return error;
}

async function createLinkedInSessionFetch({ url, session, sessionDir, signal }, runtime = pinnedRuntime()) {
  const profile = new URL(url);
  if (profile.protocol !== 'https:' || profile.hostname !== 'www.linkedin.com' || profile.port || profile.username || profile.password) {
    throw invalidConfiguration();
  }
  signal?.throwIfAborted();
  const saved = await runtime.readSession(session, { sessionDir, signal });
  signal?.throwIfAborted();
  const origin = new URL(saved.origin);
  if (origin.protocol !== 'https:' || origin.port || origin.username || origin.password
      || !['linkedin.com', profile.hostname].includes(origin.hostname)) throw invalidConfiguration();
  const cookies = createLinkedInCookieState(saved.cookies, profile.href);

  return async function linkedInSessionFetch(target, options = {}) {
    const requestUrl = new URL(target);
    const headers = new Headers(options.headers);
    // The parent transport recreates the Cookie header from its immutable
    // snapshot at every hop. Overlay this operation's response updates while
    // preserving browser-managed cookies that the server has not changed.
    // No session credentials are forwarded to other hosts or HTTP endpoints.
    const cookie = cookies.header(requestUrl.href, headers.get('cookie') ?? '');
    headers.delete('cookie');
    if (cookie) headers.set('cookie', cookie);
    const requestSignal = signal && options.signal && signal !== options.signal
      ? AbortSignal.any([signal, options.signal]) : options.signal ?? signal;
    requestSignal?.throwIfAborted();
    const resource = await runtime.readResource(requestUrl.href, {
      headers: Object.fromEntries(headers),
      userAgent: headers.get('user-agent') ?? 'fetchary/2.0',
      method: options.method ?? 'GET',
      ...(options.body === undefined ? {} : { body: options.body }),
      signal: requestSignal,
      timeout: REQUEST_TIMEOUT,
      maxResponseBytes: MAX_RESPONSE_BYTES,
      insecure: false,
      allowPrivateNetwork: false,
      followRedirects: false,
      fetch: undefined,
    }, MAX_RESPONSE_BYTES);
    requestSignal?.throwIfAborted();
    if (cookies.apply(requestUrl.href, resource.headers).authInvalidated) throw invalidSession();
    // Buffer body iteration yields numbers, while Response rejects HTTP 999.
    // This fetch-like result preserves every upstream status and supplies the
    // already bounded, decoded bytes through the library's arrayBuffer path.
    return {
      status: resource.status, headers: resource.headers, url: resource.url,
      arrayBuffer: async () => resource.body.buffer.slice(resource.body.byteOffset, resource.body.byteOffset + resource.body.byteLength),
    };
  };
}

module.exports = { createLinkedInSessionFetch, pinnedRuntime };

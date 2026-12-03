#!/usr/bin/env node
'use strict';

const os = require('node:os');
const path = require('node:path');
const { parseArgs } = require('node:util');
const { BridgeError, runOperation, validateRequest } = require('./bridge.cjs');
const { makeBrowserOwner, sanitizeEnvironment } = require('./worker.cjs');
const { knownErrorDetail } = require('./error-details.cjs');
const { startLinkedInHttpTrace } = require('./linkedin-http-diagnostics.cjs');
const { createLinkedInSessionFetch } = require('./linkedin-session-fetch.cjs');

const ERROR_NAMES = new Set(['Error', 'TypeError', 'AbortError', 'TimeoutError',
  'FetcharyFetchError', 'FetcharyBrowserError', 'FetcharyValidationError', 'FetcharyNotFoundError']);
const ERROR_PHASES = new Set(['launch', 'navigation', 'resource', 'post-load-wait', 'snapshot', 'cookies', 'login']);
const ERROR_CODES = new Set(['ECONNRESET', 'ECONNREFUSED', 'ENOTFOUND', 'EAI_AGAIN',
  'EHOSTUNREACH', 'ENETUNREACH', 'EPIPE', 'ETIMEDOUT', 'ESOCKETTIMEDOUT',
  'UND_ERR_CONNECT_TIMEOUT', 'UND_ERR_HEADERS_TIMEOUT', 'UND_ERR_BODY_TIMEOUT',
  'CERT_HAS_EXPIRED', 'CERT_NOT_YET_VALID', 'DEPTH_ZERO_SELF_SIGNED_CERT',
  'SELF_SIGNED_CERT_IN_CHAIN', 'UNABLE_TO_VERIFY_LEAF_SIGNATURE',
  'UNABLE_TO_GET_ISSUER_CERT_LOCALLY', 'ERR_TLS_CERT_ALTNAME_INVALID']);

// Upstream errors can contain authenticated URLs, request bodies and cookies.
// Copy only bounded protocol fields whose possible values are known here.
function sanitizedErrorChain(error) {
  const result = [], seen = new Set();
  while (error && typeof error === 'object' && !seen.has(error) && result.length < 5) {
    seen.add(error);
    const item = { name: ERROR_NAMES.has(error.name) ? error.name : 'OtherError' };
    if (Number.isInteger(error.status) && (error.status >= 100 && error.status <= 599 || error.status === 999)) item.status = error.status;
    if (ERROR_PHASES.has(error.phase)) item.phase = error.phase;
    if (ERROR_CODES.has(error.code)) item.code = error.code;
    const detail = knownErrorDetail(error);
    if (detail) item.detail = detail;
    result.push(item);
    error = error.cause;
  }
  return result;
}

function readAccount(dataDirectory, accountID) {
  const { DatabaseSync } = require('node:sqlite');
  let database;
  try {
    database = new DatabaseSync(path.join(dataDirectory, 'cloutdock.sqlite'), { readOnly: true, timeout: 1000 });
    if (database.prepare('PRAGMA application_id').get().application_id !== 1129071700) {
      throw new BridgeError('diagnostic_database_invalid', 'Die Datei ist keine CloutDock-Datenbank.');
    }
    const accounts = accountID
      ? database.prepare("SELECT id, url, use_session FROM accounts WHERE platform = 'linkedin' AND id = ?").all(accountID)
      : database.prepare("SELECT id, url, use_session FROM accounts WHERE platform = 'linkedin' AND enabled = 1").all();
    if (accounts.length !== 1) {
      throw new BridgeError('diagnostic_account_selection', 'Bitte genau einen aktiven LinkedIn-Account verwenden oder mit --account-id auswählen.');
    }
    const account = accounts[0];
    return validateRequest({ account: { id: account.id, platform: 'linkedin', url: account.url, useSession: account.use_session === 1 },
      sessionDir: path.join(dataDirectory, 'sessions') });
  } catch (error) {
    if (error instanceof BridgeError) throw error;
    throw new BridgeError('diagnostic_database_unavailable', 'Die CloutDock-Datenbank konnte nicht lesend geöffnet werden.');
  } finally { database?.close(); }
}

async function diagnose(request, { api, launchBrowser, createSessionFetch, signal, now } = {}) {
  let errors = [];
  const started = performance.now();
  const trace = startLinkedInHttpTrace();
  try {
    const result = await runOperation('fetch', request, {
      api: { extractSocialInsights: async (...args) => {
        try { return await api.extractSocialInsights(...args); }
        catch (error) { errors = sanitizedErrorChain(error); throw error; }
      } },
      launchBrowser, createSessionFetch, signal, now,
    });
    return { diagnosticVersion: 2, platform: 'linkedin', useSession: request.account.useSession === true,
      durationMs: Math.round(performance.now() - started),
      result: { status: result.status, reason: result.reason, count: result.count, approximate: result.approximate },
      errors, http: trace.snapshot() };
  } finally { trace.stop(); }
}

async function main() {
  if (Number(process.versions.node.split('.')[0]) < 26) {
    throw new BridgeError('runtime_version', 'Die Diagnose benötigt Node.js 26 oder neuer.');
  }
  let values;
  try { ({ values } = parseArgs({ options: { 'data-dir': { type: 'string' }, 'account-id': { type: 'string' } } })); }
  catch { throw new BridgeError('diagnostic_arguments', 'Aufruf: npm run diagnose:linkedin -- [--data-dir /absoluter/pfad] [--account-id ID]'); }
  const configured = process.env.CLOUTDOCK_DATA_DIR;
  const dataDirectory = values['data-dir'] ?? (configured && path.isAbsolute(configured) ? configured : path.join(os.homedir(), 'Library', 'Application Support', 'CloutDock'));
  if (!path.isAbsolute(dataDirectory)) throw new BridgeError('invalid_session_dir', '--data-dir benötigt einen absoluten Pfad.');
  const request = readAccount(dataDirectory, values['account-id']);
  sanitizeEnvironment();
  let api;
  try { api = require('fetchary'); }
  catch { throw new BridgeError('engine_unavailable', 'Die lokale Fetchary-Abhängigkeit fehlt.'); }
  const owner = makeBrowserOwner();
  const controller = new AbortController();
  const cancel = () => controller.abort(new BridgeError('cancelled', 'Diagnose abgebrochen.'));
  process.on('SIGINT', cancel); process.on('SIGTERM', cancel);
  const timer = setTimeout(() => controller.abort(new BridgeError('deadline', 'Zeitüberschreitung.')), 65_000);
  try {
    const result = await diagnose(request, { api, signal: controller.signal, launchBrowser: settings => owner.launchBrowser(settings), createSessionFetch: createLinkedInSessionFetch });
    process.stdout.write(`${JSON.stringify(result, null, 2)}\n`);
  } finally {
    clearTimeout(timer);
    controller.abort();
    await owner.close();
    process.off('SIGINT', cancel); process.off('SIGTERM', cancel);
  }
}

if (require.main === module) {
  // Like worker.cjs, exit after flushing output: Fetchary retains HTTP pools.
  main().then(async () => {
    await new Promise(resolve => process.stdout.write('', resolve));
    process.exit(0);
  }, async error => {
    const message = error instanceof BridgeError ? error.message : 'Die Diagnose konnte nicht abgeschlossen werden.';
    await new Promise(resolve => process.stderr.write(`${message}\n`, resolve));
    process.exit(1);
  });
}

module.exports = { sanitizedErrorChain, readAccount, diagnose };

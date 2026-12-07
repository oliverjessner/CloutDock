'use strict';

const path = require('node:path');
const {BridgeError} = require('./bridge-error.cjs');
const {validateRepository, canonicalRepositoryURL, discoverRepositories, RESERVED_OWNERS} = require('./github-repositories.cjs');
const {supportsPosts, selectLatestPost, enrichYouTubePost} = require('./latest-post.cjs');

const STATUSES = new Set(['available', 'partial', 'unavailable', 'unsupported', 'login_required', 'blocked', 'extraction_error']);
const REASONS = new Set(['not_exposed', 'unsupported', 'identity_mismatch', 'login_required', 'blocked', 'extraction_error']);
const PLATFORM_HOSTS = Object.freeze({
  instagram: ['instagram.com', 'www.instagram.com'],
  tiktok: ['tiktok.com', 'www.tiktok.com'],
  linkedin: ['linkedin.com', 'www.linkedin.com'],
  youtube: ['youtube.com', 'www.youtube.com'],
  x: ['x.com', 'www.x.com', 'twitter.com', 'www.twitter.com'],
  threads: ['threads.com', 'www.threads.com', 'threads.net', 'www.threads.net'],
  twitch: ['twitch.tv', 'www.twitch.tv'],
  github: ['github.com', 'www.github.com'],
  telegram: ['t.me', 'telegram.me', 'www.telegram.me'],
});
const RESERVED = Object.freeze({
  instagram: new Set(['accounts', 'explore', 'direct', 'p', 'reel', 'reels', 'tv', 'stories', 'about', 'developer', 'legal']),
  x: new Set(['home', 'explore', 'search', 'settings', 'messages', 'notifications', 'i', 'intent', 'compose', 'login', 'logout', 'signup']),
  twitch: new Set(['directory', 'downloads', 'jobs', 'p', 'settings', 'subscriptions', 'inventory', 'wallet', 'videos', 'login', 'signup', 'search']),
  github: RESERVED_OWNERS,
  telegram: new Set(['addlist', 'addstickers', 'addemoji', 'boost', 'c', 'confirmphone', 'invoice', 'iv', 'joinchat', 'login', 'proxy', 'setlanguage', 'share', 'socks']),
});

function isRecord(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

/** Validate profile shape before Fetchary performs its own DNS/redirect guards. */
function validateAccount(value) {
  if (!isRecord(value)) throw new BridgeError('invalid_account', 'Ein gültiger Account ist erforderlich.');
  const { id, platform } = value;
  if (typeof id !== 'string' || !/^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$/.test(id)) {
    throw new BridgeError('invalid_id', 'Die Account-ID ist ungültig.');
  }
  if (typeof platform !== 'string' || !Object.hasOwn(PLATFORM_HOSTS, platform)) {
    throw new BridgeError('unsupported', 'Diese Plattform unterstützt noch keine Follower-Zahlen.');
  }
  if (typeof value.url !== 'string') throw new BridgeError('invalid_url', 'Bitte eine vollständige HTTPS-Profil-URL eingeben.');
  const raw = value.url.trim();
  if (raw.length > 2048 || /[\s\\]/u.test(raw)) {
    throw new BridgeError('invalid_url', 'Bitte eine vollständige HTTPS-Profil-URL eingeben.');
  }
  const rawPath = raw.match(/^https:\/\/[^/;?#]+([^?#]*)/i)?.[1] ?? '';
  if (/%(?:2f|5c|2e)/i.test(rawPath) || rawPath.split('/').some(part => part === '.' || part === '..')) throw new BridgeError('invalid_url', 'Die Profil-URL enthält einen ungültigen Pfad.');
  let url;
  try { url = new URL(raw); }
  catch { throw new BridgeError('invalid_url', 'Bitte eine vollständige HTTPS-Profil-URL eingeben.'); }
  // A literal authority port is rejected even when URL normalizes :443 away.
  const authority = raw.match(/^https:\/\/([^/;?#]+)/i)?.[1] ?? '';
  if (url.protocol !== 'https:' || url.username || url.password || url.port || authority.includes(':')
      || !PLATFORM_HOSTS[platform].includes(url.hostname)) {
    throw new BridgeError('invalid_url', 'Die URL muss ein HTTPS-Profil der ausgewählten Plattform sein.');
  }
  if (/%(?:2f|5c|2e)/i.test(url.pathname)) {
    throw new BridgeError('invalid_url', 'Die Profil-URL enthält einen ungültigen Pfad.');
  }
  let parts;
  try { parts = url.pathname.split('/').filter(Boolean).map(part => decodeURIComponent(part)); }
  catch { throw new BridgeError('invalid_url', 'Die Profil-URL enthält einen ungültigen Pfad.'); }
  if(parts.some(part=>/[\s/\\\p{Cc}]/u.test(part))) throw new BridgeError('invalid_url', 'Die Profil-URL enthält einen ungültigen Pfad.');
  let valid = false;
  switch (platform) {
    case 'instagram': valid = parts.length === 1 && /^[A-Za-z0-9._]{1,30}$/.test(parts[0]) && !RESERVED.instagram.has(parts[0].toLowerCase()); break;
    case 'tiktok': valid = parts.length === 1 && /^@[A-Za-z0-9._]{1,32}$/.test(parts[0]); break;
    case 'linkedin': valid = parts.length === 2 && ['in', 'company', 'school', 'showcase'].includes(parts[0]) && /^[A-Za-z0-9_.-]+$/.test(parts[1]); break;
    case 'youtube': valid = (parts.length === 1 && /^@[^/?#@%]+$/u.test(parts[0])) || (parts.length === 2 && ['channel', 'c', 'user'].includes(parts[0]) && /^[A-Za-z0-9_.-]+$/.test(parts[1])); break;
    case 'x': valid = parts.length === 1 && /^[A-Za-z0-9_]{1,15}$/.test(parts[0]) && !RESERVED.x.has(parts[0].toLowerCase()); break;
    case 'threads': valid = parts.length === 1 && /^@[A-Za-z0-9._]{1,30}$/.test(parts[0]); break;
    case 'twitch': valid = parts.length === 1 && /^[A-Za-z0-9_]{1,25}$/.test(parts[0]) && !RESERVED.twitch.has(parts[0].toLowerCase()); break;
    case 'github': valid = parts.length === 1 && /^(?!-)[A-Za-z0-9-]{1,39}(?<!-)$/.test(parts[0]) && !RESERVED.github.has(parts[0].toLowerCase()); break;
    case 'telegram': {
      const handle = parts[0] === 's' && parts.length === 2 ? parts[1] : parts.length === 1 ? parts[0] : '';
      valid = /^[A-Za-z][A-Za-z0-9_]{3,31}$/.test(handle) && !RESERVED.telegram.has(handle.toLowerCase());
      if (valid) url.pathname = `/${handle}`;
      break;
    }
  }
  if (!valid) throw new BridgeError('invalid_profile', 'Bitte die URL eines Profils oder Kanals verwenden, nicht die eines Beitrags.');
  // Query strings (tracking tokens, tabs) and fragments are not part of identity.
  url.search = ''; url.hash = '';
  url.pathname = url.pathname.replace(/\/+$/, '');
  const canonicalHosts = { instagram:'www.instagram.com',tiktok:'www.tiktok.com',linkedin:'www.linkedin.com',youtube:'www.youtube.com',x:'x.com',threads:'www.threads.com',twitch:'www.twitch.tv',github:'github.com',telegram:'t.me' };
  url.hostname = canonicalHosts[platform];
  const normalizedParts = platform === 'telegram' && parts[0] === 's' ? parts.slice(1) : parts;
  url.pathname = '/' + normalizedParts.map((part,index) =>
    platform === 'youtube' && normalizedParts[0] === 'channel' && index === 1 ? part : part.toLowerCase()
  ).join('/');
  if (value.useSession !== undefined && typeof value.useSession !== 'boolean') {
    throw new BridgeError('invalid_account', 'Die Sitzungseinstellung ist ungültig.');
  }
  return { id, platform, url: url.toString(), useSession: value.useSession === true };
}

function validateRequest(value) {
  if (!isRecord(value)) throw new BridgeError('invalid_request', 'Die App-Anfrage ist ungültig.');
  const account = validateAccount(value.account);
  return { account, sessionDir: validateSessionDirectory(value.sessionDir) };
}

function validateSessionDirectory(sessionDir) {
  if (typeof sessionDir !== 'string' || !path.isAbsolute(sessionDir) || sessionDir.includes('\0') || sessionDir.length > 4096) {
    throw new BridgeError('invalid_session_dir', 'Das lokale Sitzungsverzeichnis ist ungültig.');
  }
  return sessionDir;
}

function metricFor(platform) { return ['youtube', 'telegram'].includes(platform) ? 'subscribers' : 'followers'; }
function baseResult(account, now = new Date()) {
  return { type: 'result', accountId: account.id, count: null, metric: metricFor(account.platform), approximate: null,
    status: 'unavailable', reason: 'not_exposed', fetchedAt: now.toISOString(), source: null };
}

/** Null stays unavailable; source metadata never implies exactness when unknown. */
function normalizeInsight(account, result, now = new Date()) {
  const platforms = account.platform === 'x' ? ['x', 'twitter'] : [account.platform];
  return normalizeMetric(baseResult(account, now), result, {platforms, kinds: ['profile', 'channel']});
}

function repositoryBaseResult(repository, now = new Date()) {
  return {...baseResult({id: repository.accountId, platform: 'github'}, now), type: 'repository_result',
    repositoryId: repository.id, metric: 'stars'};
}

function normalizeRepositoryInsight(repository, result, now = new Date()) {
  const output = repositoryBaseResult(repository, now);
  const data = result?.data;
  if (data?.metrics?.stars != null && typeof data.url !== 'string') return {...output, reason: 'identity_mismatch'};
  if (typeof data?.url === 'string') {
    try {
      if (canonicalRepositoryURL(data.url) !== repository.url) return {...output, reason: 'identity_mismatch'};
    } catch { return {...output, reason: 'identity_mismatch'}; }
  }
  return normalizeMetric(output, result, {platforms: ['github'], kinds: ['repository']});
}

function normalizeMetric(output, result, {platforms, kinds}) {
  const data = result?.data;
  if (!isRecord(data) || !isRecord(data.metrics) || !STATUSES.has(data.status)) {
    return { ...output, status: 'extraction_error', reason: 'invalid_result' };
  }
  const candidate = data.metrics[output.metric];
  output.status = data.status;
  const reason = data.unavailable?.[output.metric];
  const unavailableStatus = ['login_required', 'blocked', 'unsupported', 'extraction_error'].includes(data.status) ? data.status : 'not_exposed';
  output.reason = REASONS.has(reason) ? reason : candidate == null ? unavailableStatus : null;
  // Access walls can leave entity identification unknown. Preserve the explicit
  // access status when no metric exists; require a matching profile for values.
  if (candidate == null && ['login_required', 'blocked', 'unsupported', 'extraction_error'].includes(data.status)) return output;
  if (!platforms.includes(data.platform) || !kinds.includes(data.kind)) {
    return { ...output, status: 'unavailable', reason: 'identity_mismatch' };
  }
  if (candidate !== null && candidate !== undefined && (!Number.isSafeInteger(candidate) || candidate < 0)) {
    return { ...output, status: 'extraction_error', reason: 'invalid_count' };
  }
  if (typeof candidate === 'number' && !['identity_mismatch', 'unsupported', 'blocked', 'extraction_error'].includes(output.reason)
      && !['blocked', 'unsupported', 'extraction_error'].includes(output.status)) {
    output.count = candidate;
    const source = data.sources?.[output.metric];
    output.approximate = typeof source?.approximate === 'boolean' ? source.approximate : null;
    output.source = typeof source?.field === 'string' ? source.field.slice(0,300) : null;
    // A guarded public fallback at a login wall is usable but still carries the wall status.
    output.reason = ['login_required'].includes(output.status) ? output.status : null;
  }
  if (output.count === null && !output.reason) output.reason = unavailableStatus;
  return output;
}

function errorChain(error) {
  const chain = [];
  const seen = new Set();
  while (error && typeof error === 'object' && !seen.has(error) && chain.length < 5) {
    seen.add(error); chain.push(error); error = error.cause;
  }
  return chain;
}

const TIMEOUT_CODES = new Set(['ETIMEDOUT', 'ESOCKETTIMEDOUT', 'UND_ERR_CONNECT_TIMEOUT', 'UND_ERR_HEADERS_TIMEOUT', 'UND_ERR_BODY_TIMEOUT']);
// The pinned Fetchary timers use plain Error objects. Match only their exact
// messages; arbitrary page/transport text must not imply a timeout.
const TIMEOUT_MESSAGES = new Set(['request timed out', 'DNS lookup timed out', 'browser capture timed out']);

function classifyError(error, signal) {
  if (signal?.aborted) return { status: 'extraction_error', reason: signal.reason?.code === 'deadline' ? 'timeout' : 'cancelled' };
  // Fetchary wraps browser navigation/resource errors. Inspect bounded causes
  // for status codes without exposing upstream messages, URLs or request data.
  const chain = errorChain(error);
  const status = chain.find(item => [401,403,429,999].includes(item.status))?.status;
  if (status === 401) return { status: 'login_required', reason: 'login_required' };
  if ([403,429,999].includes(status)) return { status: 'blocked', reason: status === 429 ? 'rate_limited' : 'blocked' };
  if (chain.some(item => item.name === 'FetcharyValidationError')) return { status: 'extraction_error', reason: 'session_or_configuration_invalid' };
  if (chain.some(item => item.phase === 'launch')) return { status: 'extraction_error', reason: 'browser_unavailable' };
  if (chain.some(item => ['AbortError','TimeoutError'].includes(item.name)
      || TIMEOUT_CODES.has(item.code) || TIMEOUT_MESSAGES.has(item.message))) return { status: 'extraction_error', reason: 'timeout' };
  if (chain.some(item => item.name === 'FetcharyBrowserError' && item.phase === 'resource')) {
    return { status: 'extraction_error', reason: 'browser_capture_failed' };
  }
  return { status: 'extraction_error', reason: 'network_or_parser_error' };
}

function errorMessage(error) {
  if (error instanceof BridgeError) return error.message;
  const classification = classifyError(error);
  if (classification.status === 'login_required') return 'Die Plattform verlangt eine erneute Anmeldung.';
  if (classification.status === 'blocked') return 'Die Plattform hat den Zugriff vorübergehend eingeschränkt.';
  if (classification.reason === 'browser_unavailable') return 'Der mitgelieferte Browser konnte nicht gestartet werden. Bitte die App erneut erstellen.';
  if (classification.reason === 'browser_capture_failed') return 'Der Browser konnte die Plattformseite nicht vollständig lesen.';
  return 'Der Vorgang konnte nicht abgeschlossen werden. Bitte später erneut versuchen.';
}

function abortable(promise, signal) {
  signal?.throwIfAborted();
  if (!signal) return Promise.resolve(promise);
  return new Promise((resolve,reject) => {
    const onAbort = () => reject(signal.reason ?? new BridgeError('cancelled', 'Vorgang abgebrochen.'));
    signal.addEventListener('abort', onAbort, {once:true});
    Promise.resolve(promise).then(resolve,reject).finally(() => signal.removeEventListener('abort',onAbort));
  });
}

function extractionOptions(account, {sessionDir, signal, launchBrowser}) {
  return {
    mode: 'auto', consent: 'reject', timeout: 30_000, insecure: false, cacheTtlMs: 0, signal,
    // Keep the existing public profile configuration; repositories use the
    // same extraction lifecycle and defaults without importing account cookies.
    ...(['instagram','threads'].includes(account.platform) ? {profileRotation: 'off'} : {}),
    ...(launchBrowser ? {launchBrowser} : {}),
    ...(account.useSession ? {session: `cloutdock-${account.id}`, sessionDir} : {}),
  };
}

async function runOperation(operation, request, { api, signal, emit = () => {}, readAction, launchBrowser, now = () => new Date(), fetchImpl }) {
  if (operation === 'fetch_repository') {
    if (!isRecord(request)) throw new BridgeError('invalid_request', 'Die App-Anfrage ist ungültig.');
    const repository = validateRepository(request.repository);
    const sessionDir = validateSessionDirectory(request.sessionDir);
    try {
      const result = await abortable(api.extractSocialInsights(repository.url,
        extractionOptions({platform: 'github'}, {sessionDir, signal, launchBrowser})), signal);
      return normalizeRepositoryInsight(repository, result, now());
    } catch (error) { return {...repositoryBaseResult(repository, now()), ...classifyError(error, signal)}; }
  }
  const { account, sessionDir } = validateRequest(request);
  const session = `cloutdock-${account.id}`;
  if (operation === 'fetch_latest_post') {
    if (!supportsPosts(account.platform)) throw new BridgeError('unsupported_posts', 'Diese Plattform unterstützt noch keine Post-Extraktion.');
    const youtube = account.platform === 'youtube';
    if (typeof api?.extractPosts !== 'function') throw new BridgeError('engine_unavailable', 'Fetchary unterstützt diese Extraktion noch nicht.');
    try {
      signal?.throwIfAborted();
      const options = extractionOptions(account, {sessionDir, signal, launchBrowser});
      const result = await abortable(api.extractPosts(account.url, options), signal);
      let post = selectLatestPost(account, result);
      if (youtube && post) {
        try {
          signal?.throwIfAborted();
          const detail = await abortable(api.extractPosts(post.url, options), signal);
          post = enrichYouTubePost(account, post, result, detail);
        } catch (error) {
          if (signal?.aborted || errorChain(error).some(item => item.name === 'AbortError' || ['cancelled', 'deadline'].includes(item.code))) throw error;
          // Optional watch metadata must not discard the verified channel card.
        }
      }
      return {type: 'latest_post', accountId: account.id, post, fetchedAt: now().toISOString()};
    } catch (error) {
      const failure = classifyError(error, signal);
      if (failure.reason === 'cancelled') throw new BridgeError('cancelled', 'Vorgang abgebrochen.');
      if (failure.reason === 'timeout') throw new BridgeError('latest_post_timeout', 'Der Post-Abruf hat zu lange gedauert.');
      if (error instanceof BridgeError) throw error;
      if (failure.status === 'blocked') throw new BridgeError('latest_post_blocked', 'Die Plattform hat den Post-Zugriff eingeschränkt.');
      if (failure.status === 'login_required'
          || ['session_or_configuration_invalid', 'browser_unavailable'].includes(failure.reason)) {
        throw new BridgeError('latest_post_failed', 'Der Post konnte nicht geladen werden.');
      }
      throw new BridgeError('latest_post_network', 'Der Post konnte wegen eines Verbindungsfehlers nicht geladen werden.');
    }
  }
  if (operation === 'discover_repositories') {
    if (account.platform !== 'github') throw new BridgeError('invalid_repository', 'GitHub-Repositories gehören zu einem GitHub-Account.');
    const repositories = await discoverRepositories(account, {signal, fetchImpl});
    return {type: 'repositories', accountId: account.id, repositories};
  }
  if (operation === 'fetch') {
    try {
      const result = await abortable(api.extractSocialInsights(account.url,
        extractionOptions(account, {sessionDir, signal, launchBrowser})), signal);
      return normalizeInsight(account,result,now());
    } catch (error) { return { ...baseResult(account,now()), ...classifyError(error,signal) }; }
  }
  if (operation === 'login') {
    // LinkedIn rejects anonymous profile navigation with HTTP 999 even when its
    // sign-in page is accessible. Keep the profile identity and the session's
    // original host, but start the visible browser at that host's login route.
    const loginUrl = account.platform === 'linkedin' ? new URL('/login', account.url).href : account.url;
    try {
      await abortable(api.login(loginUrl, {
        session,sessionDir,insecure:false,timeout:300_000,signal,
        ...(launchBrowser ? {launchBrowser} : {}),
        confirm: async ({signal: loginSignal}) => {
          emit({type:'login_ready'});
          const combined = signal && loginSignal ? AbortSignal.any([signal,loginSignal]) : signal ?? loginSignal;
          const action = await abortable(readAction(),combined);
          if (!isRecord(action) || action.action !== 'confirm') {
            throw new BridgeError('cancelled','Anmeldung abgebrochen. Es wurde keine neue Sitzung gespeichert.');
          }
        },
      }),signal);
    } catch (error) {
      const chain = errorChain(error);
      const cancelled = signal?.aborted || chain.some(item => item instanceof BridgeError
        || ['AbortError','TimeoutError'].includes(item.name) || ['cancelled','deadline'].includes(item.code));
      if (!cancelled && chain.some(item => item.name === 'FetcharyBrowserError' && item.phase === 'login'
          && [403,429,999].includes(item.status))) {
        throw new BridgeError('login_blocked','Die Plattform hat das Anmeldefenster blockiert. Bitte später erneut versuchen.');
      }
      throw error;
    }
    return {type:'login_complete',accountId:account.id};
  }
  if (operation === 'logout') {
    await abortable(api.logout(session,{sessionDir,signal}),signal);
    return {type:'logout_complete',accountId:account.id};
  }
  throw new BridgeError('invalid_operation','Der angeforderte Vorgang ist unbekannt.');
}

/** Bounded NDJSON input, also used while a browser login awaits confirmation. */
class JsonLineInput {
  constructor(stream,{maxBytes=16_384,maxMessages=2}={}) {
    this.stream=stream; this.maxBytes=maxBytes; this.maxMessages=maxMessages;
    this.buffer=Buffer.alloc(0);this.queue=[];this.pending=null;this.ended=false;this.error=null;this.messages=0;
    this.onData=chunk=>this.accept(Buffer.isBuffer(chunk)?chunk:Buffer.from(chunk));
    this.onEnd=()=>{this.ended=true; if(this.buffer.length) this.fail(new BridgeError('invalid_request','Die App-Anfrage muss mit einem Zeilenumbruch enden.')); else if(this.pending) this.fail(new BridgeError('cancelled','Die App hat den Vorgang beendet.'));};
    this.onError=()=>this.fail(new BridgeError('input_error','Die App-Verbindung wurde unterbrochen.'));
    stream.on('data',this.onData);stream.on('end',this.onEnd);stream.on('error',this.onError);
  }
  accept(chunk) {
    if(this.error)return;
    this.buffer=Buffer.concat([this.buffer,chunk]);
    if(this.buffer.length>this.maxBytes) return this.fail(new BridgeError('request_too_large','Die App-Anfrage ist zu groß.'));
    let end;
    while((end=this.buffer.indexOf(10))>=0) {
      const line=this.buffer.subarray(0,end).toString('utf8');this.buffer=this.buffer.subarray(end+1);
      if(++this.messages>this.maxMessages)return this.fail(new BridgeError('too_many_messages','Zu viele App-Anfragen.'));
      let value;try{value=JSON.parse(line);}catch{return this.fail(new BridgeError('invalid_json','Die App-Anfrage enthält ungültiges JSON.'));}
      if(this.pending){const p=this.pending;this.pending=null;p.resolve(value);}else this.queue.push(value);
    }
  }
  fail(error){this.error=error; if(this.pending){this.pending.reject(error);this.pending=null;}this.stream.pause();}
  read(){
    if(this.error)return Promise.reject(this.error);
    if(this.queue.length)return Promise.resolve(this.queue.shift());
    if(this.ended)return Promise.reject(new BridgeError('cancelled','Die App hat den Vorgang beendet.'));
    if(this.pending)return Promise.reject(new BridgeError('invalid_request','Eine App-Anfrage wird bereits gelesen.'));
    return new Promise((resolve,reject)=>{this.pending={resolve,reject};});
  }
  close(){this.stream.removeListener('data',this.onData);this.stream.removeListener('end',this.onEnd);this.stream.removeListener('error',this.onError);this.stream.pause();if(this.pending){this.pending.reject(new BridgeError('cancelled','Vorgang beendet.'));this.pending=null;}}
}

module.exports={BridgeError,PLATFORM_HOSTS,validateAccount,validateRequest,normalizeInsight,normalizeRepositoryInsight,metricFor,classifyError,errorMessage,abortable,runOperation,JsonLineInput};

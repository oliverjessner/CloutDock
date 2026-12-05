'use strict';

const {BridgeError} = require('./bridge-error.cjs');

const MAX_REPOSITORIES = 1000;
const MAX_PAGE_BYTES = 2 * 1024 * 1024;
const OWNER = /^(?!-)[A-Za-z0-9-]{1,39}(?<!-)$/;
const NAME = /^[A-Za-z0-9._-]{1,100}$/;
const LOCAL_ID = /^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$/;
const RESERVED_OWNERS = new Set(['about', 'account', 'apps', 'codespaces', 'collections', 'contact', 'customer-stories', 'dashboard', 'enterprise', 'events', 'explore', 'features', 'issues', 'join', 'login', 'logout', 'marketplace', 'new', 'notifications', 'orgs', 'organizations', 'pricing', 'pulls', 'search', 'security', 'settings', 'site', 'sponsors', 'topics', 'trending']);
const invalidRepository = () => new BridgeError('invalid_repository', 'Die GitHub-Repository-Adresse ist ungültig.');
const discoveryFailure = () => new BridgeError('github_discovery_failed', 'Die öffentlichen GitHub-Repositories konnten nicht geladen werden.');
const discoveryLimit = () => new BridgeError('github_discovery_limit', 'Dieser Account hat zu viele öffentliche Repositories für eine vollständige Auswahl.');
const rateLimited = () => new BridgeError('github_rate_limited', 'Das GitHub-Anfragelimit wurde erreicht. Bitte später erneut versuchen.');

function canonicalRepositoryURL(input) {
  if (typeof input !== 'string') throw invalidRepository();
  const raw = input.trim();
  if (raw.length > 2048 || /[\s\\]/u.test(raw)) throw invalidRepository();
  const authority = raw.match(/^https:\/\/([^/;?#]+)/i)?.[1] ?? '';
  const rawPath = raw.match(/^https:\/\/[^/;?#]+([^?#]*)/i)?.[1] ?? '';
  if (authority.includes(':') || /%(?:2f|5c|2e)/i.test(rawPath)
      || rawPath.split('/').some(part => part === '.' || part === '..')) throw invalidRepository();
  let url;
  try { url = new URL(raw); } catch { throw invalidRepository(); }
  if (url.protocol !== 'https:' || !['github.com', 'www.github.com'].includes(url.hostname)
      || url.username || url.password || url.port) throw invalidRepository();
  let parts;
  try { parts = url.pathname.split('/').filter(Boolean).map(decodeURIComponent); } catch { throw invalidRepository(); }
  if (parts.length !== 2 || !OWNER.test(parts[0]) || RESERVED_OWNERS.has(parts[0].toLowerCase())) throw invalidRepository();
  const name = parts[1].replace(/\.git$/i, '');
  if (!NAME.test(name) || ['.', '..'].includes(name)) throw invalidRepository();
  return `https://github.com/${parts[0].toLowerCase()}/${name.toLowerCase()}`;
}

function validateRepository(value) {
  if (!value || typeof value !== 'object' || Array.isArray(value)
      || typeof value.id !== 'string' || !LOCAL_ID.test(value.id)
      || typeof value.accountId !== 'string' || !LOCAL_ID.test(value.accountId)) throw invalidRepository();
  return {id: value.id, accountId: value.accountId, url: canonicalRepositoryURL(value.url)};
}

function nextPage(link, expectedPath, previousPage) {
  if (!link) return null;
  const links = link.split(/,(?=\s*<)/).map(entry => entry.trim().match(/^<([^>]+)>\s*;\s*rel="([^"]+)"$/));
  if (links.some(entry => !entry)) throw discoveryFailure();
  const matches = links.filter(match => match[2].split(/\s+/).includes('next'));
  if (!matches.length) return null;
  if (matches.length !== 1) throw discoveryFailure();
  let url;
  try { url = new URL(matches[0][1]); } catch { throw discoveryFailure(); }
  const page = Number(url.searchParams.get('page'));
  const keys = [...url.searchParams.keys()];
  if (url.protocol !== 'https:' || url.hostname !== 'api.github.com' || url.username || url.password || url.port
      || url.pathname !== expectedPath || url.hash || !Number.isSafeInteger(page) || page !== previousPage + 1
      || keys.some(key => !['page', 'per_page', 'type', 'sort', 'direction'].includes(key))
      || keys.some(key => url.searchParams.getAll(key).length !== 1)
      || url.searchParams.get('per_page') !== '100' || url.searchParams.get('type') !== 'owner'
      || url.searchParams.get('sort') !== 'full_name' || url.searchParams.get('direction') !== 'asc') throw discoveryFailure();
  return page;
}

async function pageJSON(response, signal) {
  const length = Number(response.headers.get('content-length'));
  if (Number.isFinite(length) && length > MAX_PAGE_BYTES) throw discoveryFailure();
  if (!response.body) throw discoveryFailure();
  const reader = response.body.getReader();
  const chunks = [];
  let size = 0;
  try {
    for (;;) {
      signal?.throwIfAborted();
      const {value, done} = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > MAX_PAGE_BYTES) throw discoveryFailure();
      chunks.push(Buffer.from(value));
    }
  } catch (error) {
    await reader.cancel().catch(() => {});
    throw error;
  } finally { reader.releaseLock(); }
  try { return JSON.parse(Buffer.concat(chunks).toString('utf8')); } catch { throw discoveryFailure(); }
}

function discoveredRepository(row, owner) {
  if (!row || typeof row !== 'object' || Array.isArray(row) || row.private !== false
      || typeof row.owner?.login !== 'string' || row.owner.login.toLowerCase() !== owner
      || !OWNER.test(row.owner.login) || typeof row.name !== 'string' || !NAME.test(row.name)
      || typeof row.fork !== 'boolean' || typeof row.archived !== 'boolean') throw discoveryFailure();
  const githubID = typeof row.id === 'number' && Number.isSafeInteger(row.id) && row.id > 0 ? String(row.id)
    : typeof row.id === 'string' && /^[1-9]\d{0,19}$/.test(row.id) ? row.id : null;
  if (!githubID) throw discoveryFailure();
  let url;
  try { url = canonicalRepositoryURL(row.html_url); } catch { throw discoveryFailure(); }
  if (url !== `https://github.com/${owner}/${row.name.toLowerCase()}`) throw discoveryFailure();
  const stars = Number.isSafeInteger(row.stargazers_count) && row.stargazers_count >= 0 ? row.stargazers_count : null;
  return {githubID, owner: row.owner.login, name: row.name, url, stars, fork: row.fork, archived: row.archived};
}

/** Public selection metadata only. Star history always comes from Fetchary. */
async function discoverRepositories(account, {fetchImpl = globalThis.fetch, signal} = {}) {
  const owner = new URL(account.url).pathname.slice(1);
  const endpoint = `/users/${owner}/repos`;
  const repositories = new Map();
  const urls = new Map();
  let page = 1;
  try {
    while (page !== null) {
      signal?.throwIfAborted();
      if (page > MAX_REPOSITORIES / 100) throw discoveryLimit();
      const url = new URL(`https://api.github.com${endpoint}`);
      for (const [key, value] of Object.entries({type: 'owner', sort: 'full_name', direction: 'asc', per_page: '100', page: String(page)})) url.searchParams.set(key, value);
      const pageSignal = signal ? AbortSignal.any([signal, AbortSignal.timeout(15_000)]) : AbortSignal.timeout(15_000);
      const response = await fetchImpl(url.href, {signal: pageSignal, redirect: 'error', credentials: 'omit', headers: {
        Accept: 'application/vnd.github+json', 'X-GitHub-Api-Version': '2022-11-28', 'User-Agent': 'CloutDock/RepositoryDiscovery',
      }});
      if (response.status === 429 || (response.status === 403
          && (response.headers.get('x-ratelimit-remaining') === '0' || response.headers.has('retry-after')))) {
        await response.body?.cancel().catch(() => {});
        throw rateLimited();
      }
      if (!response.ok) {
        await response.body?.cancel().catch(() => {});
        throw discoveryFailure();
      }
      const rows = await pageJSON(response, pageSignal);
      if (!Array.isArray(rows) || rows.length > 100) throw discoveryFailure();
      for (const row of rows) {
        const repository = discoveredRepository(row, owner);
        if (urls.has(repository.url) && urls.get(repository.url) !== repository.githubID) throw discoveryFailure();
        const previous = repositories.get(repository.githubID);
        if (previous) urls.delete(previous.url);
        urls.set(repository.url, repository.githubID);
        repositories.set(repository.githubID, repository);
        if (repositories.size > MAX_REPOSITORIES) throw discoveryLimit();
      }
      page = nextPage(response.headers.get('link'), endpoint, page);
      if (page !== null && response.headers.get('x-ratelimit-remaining') === '0') throw rateLimited();
    }
    return [...repositories.values()];
  } catch (error) {
    if (signal?.aborted) throw signal.reason ?? new BridgeError('cancelled', 'Vorgang abgebrochen.');
    if (error instanceof BridgeError) throw error;
    throw discoveryFailure();
  }
}

module.exports = {canonicalRepositoryURL, validateRepository, discoverRepositories, RESERVED_OWNERS, MAX_REPOSITORIES};

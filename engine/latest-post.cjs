'use strict';

const {BridgeError} = require('./bridge-error.cjs');

const POST_CAPABILITIES = Object.freeze({
  instagram: Object.freeze({hosts: ['instagram.com', 'www.instagram.com'], media: ['cdninstagram.com', 'fbcdn.net']}),
  tiktok: Object.freeze({hosts: ['tiktok.com', 'www.tiktok.com'], media: ['tiktokcdn.com', 'tiktokcdn-us.com', 'tiktokcdn-eu.com', 'byteoversea.com', 'ibytedtos.com', 'ibyteimg.com', 'byteimg.com', 'muscdn.com']}),
  threads: Object.freeze({hosts: ['threads.com', 'www.threads.com', 'threads.net', 'www.threads.net'], media: ['cdninstagram.com', 'fbcdn.net']}),
  x: Object.freeze({hosts: ['x.com', 'www.x.com', 'twitter.com', 'www.twitter.com'], media: ['twimg.com']}),
  linkedin: Object.freeze({hosts: ['linkedin.com', 'www.linkedin.com'], media: ['licdn.com']}),
  youtube: Object.freeze({hosts: ['youtube.com', 'www.youtube.com'], media: ['ytimg.com']}),
});
// Fetchary scopes each selector to its first matching element. Scope the whole
// channel uploads grid, not a single thumbnail, and exclude other shelves.
const YOUTUBE_UPLOADS_SELECTOR = 'ytd-browse[page-subtype="channels"] ytd-rich-grid-renderer, ytd-browse[page-subtype="channels"] ytd-grid-renderer';
const SOURCES = new Set(['link', 'embedded-json', 'json-ld']);
const MAX_TEXT = 32_000;
const MAX_MEDIA = 20;
const MAX_POSTS = 10_000;
const invalidPosts = () => new BridgeError('latest_post_failed', 'Der Post konnte nicht geladen werden.');
const blockedPosts = () => new BridgeError('latest_post_blocked', 'Die Plattform hat den Post-Zugriff eingeschränkt.');

function supportsPosts(platform) { return typeof platform === 'string' && Object.hasOwn(POST_CAPABILITIES, platform); }

function externalHTTPS(value, maximum = 2048) {
  if (typeof value !== 'string') return null;
  const raw = value.trim();
  if (!raw || raw.length > maximum || /[\s\\\p{Cc}]/u.test(raw)) return null;
  const authority = raw.match(/^https:\/\/([^/?#]+)/i)?.[1];
  if (!authority || authority.includes(':')) return null;
  let url;
  try { url = new URL(raw); } catch { return null; }
  if (url.protocol !== 'https:' || url.username || url.password || url.port) return null;
  return url;
}

function safeMediaURL(value, platform) {
  if (!supportsPosts(platform)) return null;
  const url = externalHTTPS(value);
  if (!url || !POST_CAPABILITIES[platform].media.some(domain => url.hostname === domain || url.hostname.endsWith(`.${domain}`))) return null;
  url.hash = '';
  return url.href;
}

function postIdentity(value, platform) {
  if (!supportsPosts(platform)) return null;
  const rawPath = typeof value === 'string' ? value.trim().match(/^https:\/\/[^/?#]+([^?#]*)/i)?.[1] ?? '' : '';
  if (/%(?:2f|5c|2e)/i.test(rawPath) || rawPath.split('/').some(part => part === '.' || part === '..')) return null;
  const url = externalHTTPS(value);
  if (!url || !POST_CAPABILITIES[platform].hosts.includes(url.hostname)
      || /%(?:2f|5c|2e)/i.test(url.pathname)) return null;
  let path;
  try { path = decodeURIComponent(url.pathname); } catch { return null; }
  if (/[\s\\\p{Cc}]/u.test(path) || path.split('/').some(part => part === '.' || part === '..')) return null;
  let match;
  if (platform === 'youtube') {
    let id;
    if (path === '/watch' && url.searchParams.getAll('v').length === 1) id = url.searchParams.get('v');
    else if ((match = path.match(/^\/shorts\/([A-Za-z0-9_-]{11})\/?$/))) id = match[1];
    return typeof id === 'string' && /^[A-Za-z0-9_-]{11}$/.test(id)
      ? {id, author: null, url: `https://www.youtube.com/watch?v=${id}`} : null;
  }
  if (platform === 'threads' && (match = path.match(/^\/@([A-Za-z0-9._]{1,30})\/post\/([A-Za-z0-9_-]{1,128})\/?$/))) {
    return {id: match[2], author: match[1].toLowerCase(), url: `https://www.threads.com/@${match[1].toLowerCase()}/post/${match[2]}`};
  }
  if (platform === 'x') {
    match = path.match(/^\/i\/(?:web\/)?status\/(\d{1,30})(?:\/(?:photo|video)\/\d+)?\/?$/);
    if (match) return {id: match[1], author: null, url: `https://x.com/i/status/${match[1]}`};
    match = path.match(/^\/(\w{1,15})\/status\/(\d{1,30})(?:\/(?:photo|video)\/\d+)?\/?$/);
    if (match) return {id: match[2], author: match[1].toLowerCase(), url: `https://x.com/${match[1].toLowerCase()}/status/${match[2]}`};
  }
  if (platform === 'instagram' && (match = path.match(/^\/(?:([A-Za-z0-9._]{1,30})\/)?(p|reel|reels|tv)\/([A-Za-z0-9_-]{1,128})\/?$/))) {
    return {id: match[3], author: match[1]?.toLowerCase() ?? null,
      url: `https://www.instagram.com/${match[2] === 'reels' ? 'reel' : match[2]}/${match[3]}/`};
  }
  if (platform === 'tiktok' && (match = path.match(/^\/@([A-Za-z0-9._]{1,32})\/(video|photo)\/(\d{1,30})\/?$/))) {
    return {id: match[3], author: match[1].toLowerCase(), url: `https://www.tiktok.com/@${match[1].toLowerCase()}/${match[2]}/${match[3]}`};
  }
  if (platform === 'linkedin') {
    match = path.match(/^\/feed\/update\/urn:li:(activity|ugcPost):(\d{1,30})\/?$/);
    if (match) return {id: `${match[1]}:${match[2]}`, author: null, url: `https://www.linkedin.com/feed/update/urn:li:${match[1]}:${match[2]}/`};
    match = path.match(/^\/posts\/[^/]*-activity-(\d{1,30})(?:-[^/]*)?\/?$/);
    if (match) return {id: `activity:${match[1]}`, author: null, url: `https://www.linkedin.com/feed/update/urn:li:activity:${match[1]}/`};
  }
  return null;
}

function verifiedDate(value) {
  if (typeof value !== 'string') return null;
  const match = value.match(/^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.\d{1,3})?(?:Z|[+-]\d{2}:\d{2})$/);
  if (!match) return null;
  const [, year, month, day, hour, minute, second] = match.map(Number);
  if (year < 1000 || month < 1 || month > 12 || day < 1 || day > new Date(Date.UTC(year, month, 0)).getUTCDate()
      || hour > 23 || minute > 59 || second > 59) return null;
  const timestamp = Date.parse(value);
  if (!Number.isFinite(timestamp)) return null;
  const date = new Date(timestamp);
  return date.getUTCFullYear() >= 1000 && date.getUTCFullYear() <= 9999 ? date.toISOString() : null;
}

function accountAuthor(account) {
  const path = new URL(account.url).pathname.replace(/^\//, '').replace(/\/+$/, '');
  return (account.platform === 'linkedin' ? path : path.replace(/^@/, '')).toLowerCase();
}

function youtubeChannelKey(value, videosPage = false) {
  const url = externalHTTPS(value);
  if (!url || !POST_CAPABILITIES.youtube.hosts.includes(url.hostname)) return null;
  const rawPath = value.trim().match(/^https:\/\/[^/?#]+([^?#]*)/i)?.[1] ?? '';
  if (/%(?:2f|5c|2e)/i.test(rawPath) || rawPath.split('/').some(part => part === '.' || part === '..')) return null;
  let parts;
  try { parts = url.pathname.split('/').filter(Boolean).map(decodeURIComponent); } catch { return null; }
  if (videosPage && parts.pop() !== 'videos') return null;
  if (parts.length === 1 && /^@[^/?#@%:\s\\]+$/u.test(parts[0]) && parts[0].length <= 128) return parts[0].toLowerCase();
  if (parts.length === 2 && ['channel', 'c', 'user'].includes(parts[0]) && /^[A-Za-z0-9_.-]{1,120}$/.test(parts[1])) {
    return `${parts[0]}/${parts[0] === 'channel' ? parts[1] : parts[1].toLowerCase()}`;
  }
  return null;
}

function youtubeVideosURL(account) {
  if (!youtubeChannelKey(account.url)) throw invalidPosts();
  const url = new URL(account.url);
  url.pathname = `${url.pathname.replace(/\/+$/, '')}/videos`;
  url.search = ''; url.hash = '';
  return url.href;
}

function selectYouTubeVideo(account, result) {
  const channelKey = youtubeChannelKey(account.url);
  if (!channelKey || !result || result.type !== 'videos') throw invalidPosts();
  if ([403, 429, 999].includes(result.status)) throw blockedPosts();
  if (!Number.isInteger(result.status) || result.status < 200 || result.status >= 400
      || youtubeChannelKey(result.requestedUrl, true) !== channelKey
      || youtubeChannelKey(result.finalUrl, true) !== channelKey) throw invalidPosts();
  const rows = Array.isArray(result.data) ? result.data : Array.isArray(result.videos) ? result.videos : null;
  if (!rows || rows.length > MAX_POSTS) throw invalidPosts();
  for (const row of rows) {
    // The uploads-page/grid capture establishes channel provenance. The API
    // exposes no per-video author, date, title or poster; do not infer them.
    if (!row || row.platform !== 'youtube' || row.source !== 'a' || row.originalAttribute !== 'href') continue;
    const identity = postIdentity(row.url, 'youtube');
    if (!identity) continue;
    return {id: identity.id, platform: 'youtube', url: identity.url, authorName: null, authorHandle: channelKey,
      text: null, textTruncated: false, publishedAt: null, media: [], source: 'link'};
  }
  return null;
}

function normalizedText(value) {
  if (typeof value !== 'string') return {text: null, textTruncated: false};
  const text = value.toWellFormed().replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/g, '').trim();
  if (!text) return {text: null, textTruncated: false};
  let bounded = text.slice(0, MAX_TEXT);
  if (bounded.length < text.length && /[\uD800-\uDBFF]$/.test(bounded)) bounded = bounded.slice(0, -1);
  return {text: bounded, textTruncated: bounded.length < text.length};
}

function normalizePost(account, value) {
  if (!value || typeof value !== 'object' || Array.isArray(value) || value.platform !== account.platform
      || typeof value.id !== 'string') return null;
  const identity = postIdentity(value.url, account.platform);
  if (!identity || identity.id !== value.id) return null;
  const expectedAuthor = accountAuthor(account);
  let declaredAuthor = null;
  if (value.author != null) {
    if (typeof value.author !== 'string') return null;
    declaredAuthor = value.author.trim().replace(/^@/, '').toLowerCase();
    if (!declaredAuthor || declaredAuthor !== expectedAuthor) return null;
  }
  if (identity.author && identity.author !== expectedAuthor) return null;
  const author = declaredAuthor || identity.author;
  if (!author || author !== expectedAuthor) return null;
  const media = [];
  for (const item of Array.isArray(value.media) ? value.media : []) {
    if (!item || !['image', 'video'].includes(item.type)) continue;
    const url = safeMediaURL(item.url, account.platform);
    if (!url || media.some(existing => existing.type === item.type && existing.url === url)) continue;
    // The public API still has no separate thumbnail field. Declared preview
    // images arrive as ordinary image media; never guess one from a video URL.
    media.push({type: item.type, url, previewURL: null});
    if (media.length === MAX_MEDIA) break;
  }
  let url = identity.url;
  if (account.platform === 'x' && !identity.author) url = `https://x.com/${author}/status/${identity.id}`;
  return {id: identity.id, platform: account.platform, url, authorName: null, authorHandle: author,
    ...normalizedText(value.text), publishedAt: verifiedDate(value.publishedAt), media,
    source: SOURCES.has(value.source) ? value.source : null};
}

function selectLatestPost(account, result) {
  if (!supportsPosts(account.platform)) throw new BridgeError('unsupported_posts', 'Diese Plattform unterstützt noch keine Post-Extraktion.');
  if (account.platform === 'youtube') return selectYouTubeVideo(account, result);
  if (!result || typeof result !== 'object' || Array.isArray(result)
      || (typeof result.type === 'string' && result.type !== 'posts')) throw invalidPosts();
  if ([403, 429, 999].includes(result.status)) throw blockedPosts();
  const rows = Array.isArray(result.data) ? result.data : Array.isArray(result.posts) ? result.posts : null;
  if (!rows || rows.length > MAX_POSTS) throw invalidPosts();
  if (result.status !== undefined && (!Number.isSafeInteger(result.status) || result.status >= 400)) throw invalidPosts();
  if (result.finalUrl !== undefined) {
    const final = externalHTTPS(result.finalUrl);
    if (!final || !POST_CAPABILITIES[account.platform].hosts.includes(final.hostname)
        || final.pathname.replace(/\/+$/, '').toLowerCase() !== new URL(account.url).pathname.replace(/\/+$/, '').toLowerCase()) throw invalidPosts();
  }
  const unique = new Map();
  for (const row of rows) {
    const post = normalizePost(account, row);
    if (!post) continue;
    const key = `${post.platform}:${post.id}`;
    const previous = unique.get(key);
    if (!previous) unique.set(key, post);
    else {
      // Enrich an existing identity without letting the duplicate's position
      // make a pinned post appear newer than a different dated post.
      previous.publishedAt ||= post.publishedAt;
      if (!previous.text && post.text) { previous.text = post.text; previous.textTruncated = post.textTruncated; }
      if (!previous.media.length) previous.media = post.media;
      previous.source ||= post.source;
    }
  }
  const posts = [...unique.values()];
  let newest = null;
  for (const post of posts) {
    if (post.publishedAt && (!newest || post.publishedAt > newest.publishedAt)) newest = post;
  }
  return newest || posts[0] || null;
}

module.exports = {POST_CAPABILITIES, YOUTUBE_UPLOADS_SELECTOR, supportsPosts, safeMediaURL, postIdentity, verifiedDate, selectLatestPost, youtubeVideosURL};

'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const path = require('node:path');
const os = require('node:os');
const {runOperation, BridgeError} = require('../bridge.cjs');
const {POST_CAPABILITIES, YOUTUBE_UPLOADS_SELECTOR, supportsPosts, safeMediaURL, postIdentity, verifiedDate, selectLatestPost, youtubeVideosURL} = require('../latest-post.cjs');

const account = {id: 'latest-post-fixture', platform: 'x', url: 'https://x.com/example', useSession: false};
const request = {account, sessionDir: '/tmp/cloutdock-post-fixture'};
const fetchedAt = new Date('2026-12-06T12:00:00Z');
const post = (id = '123', changes = {}) => ({id, platform: 'x', url: `https://x.com/example/status/${id}`,
  rawUrl: `/example/status/${id}`, author: 'example', text: 'A plain-text post', publishedAt: null, media: [], source: 'link', ...changes});
const select = rows => selectLatestPost(account, {data: rows});
const youtubeAccount = {...account, platform: 'youtube', url: 'https://www.youtube.com/@example'};
const videoID = 'AbCdeF_12-3';
const video = (url = `https://www.youtube.com/watch?v=${videoID}`, changes = {}) =>
  ({url, rawUrl: url, source: 'a', originalAttribute: 'href', platform: 'youtube', extension: null, contentType: null, ...changes});
const videos = (rows, current = youtubeAccount, changes = {}) => ({type: 'videos', data: rows, status: 200,
  requestedUrl: youtubeVideosURL(current), finalUrl: youtubeVideosURL(current), ...changes});

test('newest dated post wins unsorted extraction order and an older pinned post', () => {
  const result = select([post('1', {publishedAt: '2026-01-01T10:00:00Z', pinned: true}),
    post('3', {publishedAt: '2026-12-03T10:00:00Z'}), post('2', {publishedAt: '2026-11-02T10:00:00Z'})]);
  assert.equal(result.id, '3'); assert.equal(result.publishedAt, '2026-12-03T10:00:00.000Z');
});

test('without verified dates the first eligible post is used without inventing a publication time', () => {
  const result = select([post('1', {author: 'someone-else'}), post('2'), post('3')]);
  assert.equal(result.id, '2'); assert.equal(result.publishedAt, null);
  assert.equal(select([post('1'), post('2', {publishedAt: '2026-01-01T00:00:00Z'})]).id, '2');
});

test('calendar-invalid, ambiguous, relative and numeric publication values are not trusted dates', () => {
  for (const date of ['yesterday', '2026-02-30T12:00:00Z', '2026-01-01', '2026-01-01T12:00:00',
    '2026-13-01T12:00:00Z', '2026-01-01T25:00:00Z', 1_700_000_000, null]) assert.equal(verifiedDate(date), null);
  assert.equal(verifiedDate('2024-02-29T12:00:00Z'), '2024-02-29T12:00:00.000Z');
  const result = select([post('1', {publishedAt: '2026-01-01T12:00:00+02:00'}), post('2', {publishedAt: '2026-01-01T11:00:00Z'})]);
  assert.equal(result.id, '2', 'ordering must compare normalized instants rather than original timezone strings');
});

test('duplicates retain one verified identity and can supply missing date or caption metadata', () => {
  const result = select([post('1', {text: null}), post('1', {text: 'Restored caption', publishedAt: '2026-12-01T00:00:00Z'}),
    post('2', {publishedAt: '2026-01-01T00:00:00Z'})]);
  assert.equal(result.id, '1'); assert.equal(result.text, 'Restored caption');
  assert.equal(result.publishedAt, '2026-12-01T00:00:00.000Z');
});

test('foreign accounts, conflicting URL authors, ID mismatches and foreign platforms cannot become the latest post', () => {
  for (const changes of [{author: 'someone'}, {url: 'https://x.com/someone/status/123'},
    {url: 'https://x.com/example/status/456'}, {platform: 'instagram'}, {author: {name: 'example'}},
    {url: 'https://x.com.attacker.invalid/example/status/123'}, {url: 'javascript:alert(1)'},
    {url: 'https://secret@x.com/example/status/123'}, {url: 'https://x.com:443/example/status/123'}]) {
    assert.equal(select([post('123', changes)]), null);
  }
});

test('platform identity validation recognizes actual Fetchary post IDs and account author keys', () => {
  const fixtures = [
    ['instagram', 'https://www.instagram.com/example', 'ABC_def', 'https://www.instagram.com/p/ABC_def/', 'example'],
    ['threads', 'https://www.threads.com/@example', 'ABC_def', 'https://www.threads.net/@example/post/ABC_def', null],
    ['tiktok', 'https://www.tiktok.com/@example', '123', 'https://www.tiktok.com/@example/video/123', null],
    ['x', 'https://x.com/example', '123', 'https://twitter.com/example/status/123/photo/1?ref=test#tracking', null],
    ['linkedin', 'https://www.linkedin.com/company/example', 'activity:123', 'https://www.linkedin.com/posts/example-post-activity-123-suffix', 'company/example'],
  ];
  for (const [platform, profile, id, url, author] of fixtures) {
    const result = selectLatestPost({...account, platform, url: profile}, {posts: [{...post(id), platform, url, author}]});
    assert.ok(result, platform); assert.equal(result.id, id); assert.equal(result.authorHandle, platform === 'linkedin' ? 'company/example' : 'example');
    assert.equal(result.authorName, null, 'the API does not provide a verified author display name');
  }
  assert.equal(selectLatestPost({...account, platform: 'linkedin', url: 'https://www.linkedin.com/company/example'},
    {data: [{...post('activity:123'), platform: 'linkedin', url: 'https://www.linkedin.com/feed/update/urn:li:activity:123/', author: 'in/example'}]}), null);
});

test('ownerless Instagram, LinkedIn and X post links require a verified account author', () => {
  const instagram = {...account, platform: 'instagram', url: 'https://www.instagram.com/example'};
  const data = {...post('ABC'), platform: 'instagram', url: 'https://www.instagram.com/p/ABC/', author: null};
  assert.equal(selectLatestPost(instagram, {data: [data]}), null);
  assert.equal(select([post('123', {url: 'https://x.com/i/status/123', author: null})]), null);
  assert.equal(select([post('123', {url: 'https://x.com/i/status/123', author: 'example'})]).url, 'https://x.com/example/status/123');
  assert.equal(select([post('123', {url: 'https://x.com/i/web/status/123', author: 'example'})]).url, 'https://x.com/example/status/123');
});

test('text, image and video posts retain known media types without guessing a video preview', () => {
  const result = select([post('123', {media: [
    {type: 'image', url: 'https://pbs.twimg.com/media/photo.jpg'},
    {type: 'video', url: 'https://video.twimg.com/video/movie.mp4', previewURL: 'https://pbs.twimg.com/guessed.jpg'},
    {type: 'image', url: 'https://pbs.twimg.com/media/photo.jpg#duplicate'},
    {type: 'audio', url: 'https://video.twimg.com/voice.mp3'},
  ]})]);
  assert.deepEqual(result.media, [{type: 'image', url: 'https://pbs.twimg.com/media/photo.jpg', previewURL: null},
    {type: 'video', url: 'https://video.twimg.com/video/movie.mp4', previewURL: null}]);
  assert.deepEqual(select([post('1', {text: null, media: null})]).media, []);
  assert.equal(select([post('1', {text: null})]).text, null);
});

test('media URLs are restricted to exact platform CDN families and verified HTTPS authorities', () => {
  const valid = [
    ['instagram', 'https://scontent.cdninstagram.com/photo.jpg'], ['threads', 'https://scontent.fbcdn.net/photo.jpg'],
    ['x', 'https://pbs.twimg.com/media/photo.jpg?format=jpg&name=small'], ['linkedin', 'https://media.licdn.com/photo.jpg'],
    ...POST_CAPABILITIES.tiktok.media.map(host => ['tiktok', `https://video.${host}/clip.mp4`]),
  ];
  for (const [platform, url] of valid) assert.ok(safeMediaURL(url, platform), `${platform}: ${url}`);
  for (const url of ['http://pbs.twimg.com/photo.jpg', 'https://pbs.twimg.com.attacker.invalid/photo.jpg',
    'https://evil-twimg.com/photo.jpg', 'https://127.0.0.1/private', 'https://[::1]/private',
    'https://localhost/private', 'https://secret@pbs.twimg.com/photo.jpg', 'https://pbs.twimg.com:443/photo.jpg',
    'file:///private/photo.jpg', 'data:image/svg+xml,script', 'https://pbs.twimg.com/a\nb']) assert.equal(safeMediaURL(url, 'x'), null, url);
  assert.equal(safeMediaURL('https://pbs.twimg.com/photo.jpg', 'instagram'), null);
  assert.deepEqual(select([post('1', {media: [{type: 'image', url: 'https://unknown.example/image.jpg'}]})]).media, []);
});

test('caption text stays plain and bounded, with explicit truncation rather than silently pretending to be complete', () => {
  const literal = '<b>Plain text</b>\n\u0000Caption';
  assert.equal(select([post('1', {text: literal})]).text, '<b>Plain text</b>\nCaption');
  assert.equal(select([post('1', {text: 'a'.repeat(25_000)})]).textTruncated, false);
  const result = select([post('1', {text: 'a'.repeat(31_999) + '😀more'})]);
  assert.equal(result.text.length, 31_999);
  assert.equal(result.textTruncated, true);
  assert.equal(select([post('1', {text: ''})]).text, null);
  const bounded = select([post('1', {text: '字'.repeat(40_000), media: Array.from({length: 100}, (_, index) =>
    ({type: 'image', url: `https://pbs.twimg.com/${index}/${'x'.repeat(1800)}`}))})]);
  assert.equal(bounded.media.length, 20);
  assert.ok(Buffer.byteLength(JSON.stringify(bounded)) < 256 * 1024);
});

test('post URL validation rejects encoded traversal, credentials, wrong routes and malformed identities', () => {
  for (const url of ['https://x.com/example/status/123/extra', 'https://x.com/example/status/123%2fother',
    'https://x.com/example/../status/123', 'https://x.com/example/status/%2e%2e',
    'https://x.com/example/status/123%00', 'http://x.com/example/status/123']) assert.equal(postIdentity(url, 'x'), null, url);
});

test('empty arrays are successful empty results, while malformed data and access-wall redirects are failures', () => {
  assert.equal(select([]), null);
  assert.equal(selectLatestPost(account, {posts: []}), null);
  for (const result of [{}, {data: {}}, {data: [], status: 401}, {data: [], finalUrl: 'https://x.com/i/flow/login'},
    {data: [], finalUrl: 'https://x.com/another'}, {data: Array(10_001).fill(null)}, {type: 'social-insights', data: []}]) {
    assert.throws(() => selectLatestPost(account, result), {code: 'latest_post_failed'});
  }
  for (const status of [403, 429, 999]) assert.throws(() => selectLatestPost(account, {data: [], status}), {code: 'latest_post_blocked'});
});

test('a single central capability table prevents unsupported platforms from invoking post extraction', async () => {
  assert.deepEqual(Object.keys(POST_CAPABILITIES).sort(), ['instagram', 'linkedin', 'threads', 'tiktok', 'x', 'youtube']);
  for (const [platform, url] of [['github', 'https://github.com/example'],
    ['twitch', 'https://www.twitch.tv/example'], ['telegram', 'https://t.me/example']]) {
    assert.equal(supportsPosts(platform), false);
    await assert.rejects(runOperation('fetch_latest_post', {...request, account: {...account, platform, url}},
      {api: {extractPosts() { assert.fail(platform); }}}), {code: 'unsupported_posts'});
  }
  assert.equal(supportsPosts('__proto__'), false);
});

test('latest-post extraction shares follower options and uses sessions only when explicitly enabled', async () => {
  let observed;
  const launchBrowser = () => {};
  for (const useSession of [false, true]) {
    const result = await runOperation('fetch_latest_post', {...request, account: {...account, useSession}}, {
      now: () => fetchedAt, launchBrowser, api: {async extractPosts(url, options) { observed = {url, options}; return {data: [post()]}; }},
    });
    assert.equal(result.type, 'latest_post'); assert.equal(result.accountId, account.id);
    assert.equal(result.fetchedAt, fetchedAt.toISOString()); assert.equal(result.post.id, '123');
    assert.equal(observed.url, account.url); assert.equal(observed.options.mode, 'auto');
    assert.equal(observed.options.timeout, 30_000); assert.equal(observed.options.insecure, false);
    assert.equal(observed.options.consent, 'reject'); assert.equal(observed.options.cacheTtlMs, 0);
    assert.equal(observed.options.launchBrowser, launchBrowser);
    assert.equal('session' in observed.options, useSession);
    if (useSession) { assert.equal(observed.options.session, `cloutdock-${account.id}`); assert.equal(observed.options.sessionDir, request.sessionDir); }
  }
  const empty = await runOperation('fetch_latest_post', request, {api: {extractPosts: async () => ({data: []})}});
  assert.equal(empty.post, null);
  assert.equal('count' in empty, false, 'post extraction cannot manufacture or replace follower metrics');
});

test('network failures, timeouts, access walls and malformed responses use safe post-specific protocol codes', async () => {
  for (const [error, code] of [[new Error('PRIVATE UPSTREAM MESSAGE'), 'latest_post_network'],
    [Object.assign(new Error('secret'), {code: 'ETIMEDOUT'}), 'latest_post_timeout'],
    [Object.assign(new Error('secret Chrome executable path'), {name: 'FetcharyBrowserError', phase: 'launch'}), 'latest_post_failed'],
    [Object.assign(new Error('secret'), {status: 429}), 'latest_post_blocked'],
    [Object.assign(new Error('secret'), {status: 999}), 'latest_post_blocked']]) {
    await assert.rejects(runOperation('fetch_latest_post', request, {api: {extractPosts: async () => { throw error; }}}), failure =>
      failure.code === code && !failure.message.includes('PRIVATE') && !failure.message.includes('secret'));
  }
  await assert.rejects(runOperation('fetch_latest_post', request, {api: {extractPosts: async () => ({unexpected: true})}}), {code: 'latest_post_failed'});
  await assert.rejects(runOperation('fetch_latest_post', request, {api: {}}), {code: 'engine_unavailable'});
});

test('cancellation and overall deadlines stop post extraction without starting another API request', async () => {
  for (const [reason, code] of [['cancelled', 'cancelled'], ['deadline', 'latest_post_timeout']]) {
    const controller = new AbortController(); controller.abort(new BridgeError(reason, 'private reason'));
    await assert.rejects(runOperation('fetch_latest_post', request, {signal: controller.signal,
      api: {extractPosts() { assert.fail('an already-aborted request must not reach Fetchary'); }}}), {code});
  }
});

test('YouTube watch and Shorts links normalize to one safe video identity without invented metadata', () => {
  for (const url of [`https://www.youtube.com/watch?v=${videoID}&feature=shared#tracking`, `https://www.youtube.com/shorts/${videoID}`]) {
    const result = selectLatestPost(youtubeAccount, videos([video(url), video()]));
    assert.equal(result.id, videoID); assert.equal(result.url, `https://www.youtube.com/watch?v=${videoID}`);
    assert.equal(result.authorHandle, '@example'); assert.equal(result.source, 'link');
    assert.equal(result.text, null); assert.equal(result.publishedAt, null); assert.deepEqual(result.media, []);
  }
});

test('YouTube videos require the same requested and final channel uploads page and exclude embeds or media wrappers', () => {
  for (const changes of [{requestedUrl: undefined}, {finalUrl: undefined}, {finalUrl: 'https://www.youtube.com/@foreign/videos'},
    {finalUrl: 'https://www.youtube.com/@example/shorts'}, {requestedUrl: 'https://www.youtube.com/@foreign/videos'}]) {
    assert.throws(() => selectLatestPost(youtubeAccount, videos([video()], youtubeAccount, changes)), {code: 'latest_post_failed'});
  }
  for (const candidate of [video(`https://www.youtube.com/embed/${videoID}`, {source: 'iframe', originalAttribute: 'src'}),
    video(`https://www.youtube-nocookie.com/embed/${videoID}`), video('https://video.example/movie.mp4'),
    video(`https://www.youtube.com/watch?v=${videoID}&v=ZyXwvU_98-7`), video('https://www.youtube.com/watch?v=short'),
    video(undefined, {source: 'json-ld', originalAttribute: 'url'})]) {
    assert.equal(selectLatestPost(youtubeAccount, videos([candidate])), null);
  }
});

test('YouTube channel provenance preserves canonical profile forms, channel-ID case and decoded Unicode handles', () => {
  for (const [profile, key] of [['@example', '@example'], ['channel/UCCaseSensitiveID', 'channel/UCCaseSensitiveID'],
    ['c/example', 'c/example'], ['user/example', 'user/example'], ['@k%C3%B6ln', '@köln']]) {
    const current = {...youtubeAccount, url: `https://www.youtube.com/${profile}`};
    assert.equal(selectLatestPost(current, videos([video()], current)).authorHandle, key);
    assert.equal(youtubeVideosURL(current), `${current.url}/videos`);
  }
  const current = {...youtubeAccount, url: 'https://www.youtube.com/channel/UCCaseSensitiveID'};
  assert.throws(() => selectLatestPost(current, videos([video()], current,
    {finalUrl: 'https://www.youtube.com/channel/uccasesensitiveid/videos'})), {code: 'latest_post_failed'});
});

test('YouTube detail requests invoke only extractVideos once with the uploads-grid scope and preserve session configuration', async () => {
  for (const useSession of [false, true]) {
    let calls = 0;
    const result = await runOperation('fetch_latest_post', {...request, account: {...youtubeAccount, useSession}}, {api: {
      extractPosts() { assert.fail('YouTube must not invoke the unsupported posts API'); },
      async extractVideos(url, options) {
        calls++; assert.equal(url, `${youtubeAccount.url}/videos`);
        assert.deepEqual(options.includeSelectors, [YOUTUBE_UPLOADS_SELECTOR]);
        assert.equal(options.insecure, false); assert.equal(options.timeout, 30_000);
        assert.equal('session' in options, useSession);
        return videos([video()]);
      },
    }});
    assert.equal(calls, 1); assert.equal(result.type, 'latest_post'); assert.equal(result.post.platform, 'youtube');
  }
  let followerCalls = 0;
  const followers = await runOperation('fetch', {...request, account: youtubeAccount}, {api: {
    extractVideos() { assert.fail('Follower refresh must not fetch videos'); },
    async extractSocialInsights() { followerCalls++; return {data: {platform: 'youtube', kind: 'channel', status: 'available',
      metrics: {subscribers: 123}, sources: {subscribers: {field: 'subscribers', approximate: false}}}}; },
  }});
  assert.equal(followerCalls, 1); assert.equal(followers.metric, 'subscribers'); assert.equal(followers.count, 123);
});

let fetchary;
try { fetchary = require('fetchary'); } catch (error) { if (error.code !== 'MODULE_NOT_FOUND') throw error; }
const installedAPI = {skip: fetchary ? false : 'Run npm ci to install Fetchary for its public post API integration check.'};

test('the installed extractVideos API restricts YouTube discovery to the channel uploads grid before normalization', installedAPI, async () => {
  const foreignID = 'ZyXwvU_98-7';
  let upstream, calls = 0;
  const result = await runOperation('fetch_latest_post', {...request, account: youtubeAccount}, {api: {async extractVideos(url, options) {
    calls++;
    upstream = await fetchary.extractVideos(url, {...options, mode: 'http',
      lookup: async () => [{address: '93.184.216.34', family: 4}],
      fetch: async target => { assert.equal(target, `${youtubeAccount.url}/videos`); return new Response(
        '<html><body><ytd-browse page-subtype="channels"><ytd-rich-grid-renderer>'
        + `<a href="/watch?v=${videoID}">Owned upload</a><a href="/watch?v=${videoID}">Duplicate thumbnail</a>`
        + `<iframe src="https://www.youtube.com/embed/${foreignID}"></iframe></ytd-rich-grid-renderer>`
        + `<section id="recommendations"><a href="/watch?v=${foreignID}">Outside recommendation</a></section>`
        + '</ytd-browse></body></html>', {headers: {'content-type': 'text/html'}}); },
      launchBrowser() { assert.fail('YouTube public API fixture must not launch a browser'); },
    });
    return upstream;
  }}});
  assert.equal(calls, 1); assert.equal(result.post.id, videoID);
  assert.equal(upstream.data.some(row => row.source === 'a' && row.url.includes(foreignID)), false);
  assert.equal(upstream.data.some(row => row.source === 'iframe'), true, 'the adapter must independently reject embedded videos even within the grid');
  assert.deepEqual(result.post.media, []); assert.equal(result.post.publishedAt, null);
});

async function installedPostFixture(current, body) {
  let upstream;
  const result = await runOperation('fetch_latest_post', {...request, account: current}, {api: {async extractPosts(url, options) {
    upstream = await fetchary.extractPosts(url, {...options, mode: 'http',
      lookup: async host => { assert.equal(host, new URL(current.url).hostname); return [{address: '93.184.216.34', family: 4}]; },
      fetch: async target => { assert.equal(target, current.url); return new Response(
        `<html><head><link rel="canonical" href="${current.url}"></head><body>${body}</body></html>`,
        {headers: {'content-type': 'text/html'}}); },
      launchBrowser() { assert.fail('public API regression fixtures must not launch a browser'); },
    });
    return upstream;
  }}});
  return {result, upstream};
}

test('the installed API preserves a declared Instagram grid preview without fabricating a date or video thumbnail field', installedAPI, async () => {
  const current = {...account, platform: 'instagram', url: 'https://www.instagram.com/example'};
  const image = 'https://scontent.cdninstagram.com/declared-grid-preview.jpg';
  const payload = {data: {xdt_api__v1__feed__user_timeline_graphql_connection: {edges: [{node: {
    code: 'GRID', user: {username: 'example'}, product_type: 'clips', caption: {text: 'Verified grid caption'}, display_uri: image,
  }}]}}};
  const {result, upstream} = await installedPostFixture(current, `<script type="application/json">${JSON.stringify(payload)}</script>`);
  assert.equal(upstream.data.length, 1);
  assert.equal(result.post.id, 'GRID'); assert.equal(result.post.text, 'Verified grid caption');
  assert.equal(result.post.publishedAt, null);
  assert.deepEqual(result.post.media, [{type: 'image', url: image, previewURL: null}]);
  assert.equal(result.post.source, 'embedded-json');
});

test('an authoritative Instagram attachment replaces an earlier declared preview instead of increasing the media count', installedAPI, async () => {
  const current = {...account, platform: 'instagram', url: 'https://www.instagram.com/example'};
  const node = {code: 'GRID', user: {username: 'example'}, caption: {text: 'Caption'}};
  const attachment = 'https://scontent.cdninstagram.com/actual-attachment.jpg';
  const payload = {data: {xdt_api__v1__feed__user_timeline_graphql_connection: {edges: [
    {node: {...node, display_uri: 'https://scontent.cdninstagram.com/preview.jpg'}},
    {node: {...node, image_versions2: {candidates: [{url: attachment, width: 1200, height: 900}]}}},
  ]}}};
  const {result, upstream} = await installedPostFixture(current, `<script type="application/json">${JSON.stringify(payload)}</script>`);
  assert.equal(upstream.data.length, 1);
  assert.deepEqual(result.post.media, [{type: 'image', url: attachment, previewURL: null}]);
});

test('the installed API reads native X caption and its verified inert photo overlay without copying decorative media', installedAPI, async () => {
  const {result} = await installedPostFixture(account, '<article><header><a rel="author" href="https://x.com/example">Example</a></header>'
    + '<a href="https://x.com/example/status/123"><time datetime="2026-12-01T12:00:00Z">Date</time></a>'
    + '<div dir="auto" class="letterforms-chirp">Native X caption</div>'
    + '<div class="photo-frame"><div inert><img src="https://pbs.twimg.com/media/native-photo.jpg"></div>'
    + '<a href="https://x.com/example/status/123/photo/1">Photo</a></div>'
    + '<img src="https://pbs.twimg.com/profile_images/avatar.jpg"></article>');
  assert.equal(result.post.text, 'Native X caption');
  assert.equal(result.post.publishedAt, '2026-12-01T12:00:00.000Z');
  assert.deepEqual(result.post.media, [{type: 'image', url: 'https://pbs.twimg.com/media/native-photo.jpg', previewURL: null}]);
});

test('the installed API resolves TikTok module authors and preserves provided date, caption and real video URL', installedAPI, async () => {
  const current = {...account, platform: 'tiktok', url: 'https://www.tiktok.com/@example'};
  const item = {id: '123', author: '77', desc: 'TikTok module caption', createTime: '1735689600',
    video: {playAddr: 'https://v16.tiktokcdn.com/video.mp4', cover: 'https://p16.tiktokcdn.com/not-a-guaranteed-thumbnail.jpg'}};
  const payload = {ItemModule: {'123': item, '321': {...item, id: '321'}},
    ItemList: {'user-post': {list: ['123']}}, UserModule: {users: {'77': {id: '77', uniqueId: 'example'}}}};
  const {result, upstream} = await installedPostFixture(current, `<script type="application/json">${JSON.stringify(payload)}</script>`);
  assert.equal(upstream.data.length, 1, 'unlisted module items must not become profile posts');
  assert.equal(result.post.id, '123'); assert.equal(result.post.text, 'TikTok module caption');
  assert.equal(result.post.publishedAt, '2025-01-01T00:00:00.000Z');
  assert.deepEqual(result.post.media, [{type: 'video', url: 'https://v16.tiktokcdn.com/video.mp4', previewURL: null}]);
});

test('authenticated HTTP999 survives the actual public API sanitizer and becomes an explicit post access block', installedAPI, async t => {
  const sessionDir = await fs.mkdtemp(path.join(os.tmpdir(), 'cloutdock-post-session-fixture-'));
  t.after(() => fs.rm(sessionDir, {recursive: true, force: true}));
  await fs.chmod(sessionDir, 0o700);
  const current = {...account, platform: 'linkedin', url: 'https://www.linkedin.com/in/example', useSession: true};
  const filename = path.join(sessionDir, `cloutdock-${current.id}.json`);
  const session = {version: 1, origin: 'https://www.linkedin.com', savedAt: fetchedAt.toISOString(), cookies: [
    {name: 'li_at', value: 'PRIVATE_FIXTURE_COOKIE', domain: 'www.linkedin.com', hostOnly: true, path: '/', secure: true, httpOnly: true, expires: -1},
  ]};
  await fs.writeFile(filename, `${JSON.stringify(session)}\n`, {mode: 0o600});
  const before = await fs.readFile(filename), stat = await fs.stat(filename);
  for (const status of [999, 403, 429]) await t.test(`HTTP ${status}`, async () => {
    let sanitized;
    await assert.rejects(runOperation('fetch_latest_post', {account: current, sessionDir}, {api: {async extractPosts(url, options) {
      try {
        return await fetchary.extractPosts(url, {...options, mode: 'http',
          lookup: async () => [{address: '93.184.216.34', family: 4}],
          fetch: async (_target, settings) => {
            assert.equal(/(?:^|;\s*)li_at=/.test(settings.headers.cookie ?? ''), true);
            throw new fetchary.FetcharyFetchError('PRIVATE_FIXTURE_COOKIE request failure',
              {status, url: 'https://www.linkedin.com/in/example?PRIVATE_FIXTURE_COOKIE', body: 'PRIVATE_FIXTURE_COOKIE'});
          },
          launchBrowser() { assert.fail('a blocked HTTP fixture must not launch a browser'); },
        });
      } catch (error) { sanitized = error; throw error; }
    }}}), failure => failure.code === 'latest_post_blocked' && !failure.message.includes('PRIVATE_FIXTURE_COOKIE'));
    assert.equal(sanitized.status, status);
    assert.equal(sanitized.url, undefined); assert.equal(sanitized.body, undefined);
    assert.equal(sanitized.message.includes('PRIVATE_FIXTURE_COOKIE'), false);
    assert.deepEqual(await fs.readFile(filename), before);
    const after = await fs.stat(filename);
    assert.equal(after.mtimeMs, stat.mtimeMs); assert.equal(after.mode & 0o777, 0o600);
  });
});

test('the installed public Fetchary API extracts actual post metadata across all five supported platforms',
  {skip: fetchary ? false : 'Run npm ci to install Fetchary for its public post API integration check.'}, async t => {
    assert.equal(typeof fetchary.extractPosts, 'function', 'the pinned dependency must expose the public post API');
    const fixtures = [
      ['x', 'https://x.com/example', '123', 'https://x.com/example/status/123', 'https://pbs.twimg.com/photo.jpg'],
      ['instagram', 'https://www.instagram.com/example', 'ABC', 'https://www.instagram.com/p/ABC/', 'https://scontent.cdninstagram.com/photo.jpg'],
      ['threads', 'https://www.threads.com/@example', 'ABC', 'https://www.threads.com/@example/post/ABC', 'https://scontent.fbcdn.net/photo.jpg'],
      ['tiktok', 'https://www.tiktok.com/@example', '123', 'https://www.tiktok.com/@example/photo/123', 'https://p16.tiktokcdn.com/photo.jpg'],
      ['linkedin', 'https://www.linkedin.com/in/example', 'activity:123', 'https://www.linkedin.com/feed/update/urn:li:activity:123/', 'https://media.licdn.com/photo.jpg'],
    ];
    for (const [platform, profile, id, permalink, image] of fixtures) await t.test(platform, async () => {
      let captures = 0;
      const current = {...account, platform, url: profile};
      const result = await runOperation('fetch_latest_post', {...request, account: current}, {api: {async extractPosts(url, options) {
        const upstream = await fetchary.extractPosts(url, {...options, mode: 'http',
          lookup: async host => { assert.equal(host, new URL(profile).hostname); return [{address: '93.184.216.34', family: 4}]; },
          fetch: async target => { captures++; assert.equal(target, profile); return new Response(
            `<html><head><link rel="canonical" href="${profile}"></head><body><article>`
            + `<header><a rel="author" href="${profile}">Example</a></header><a href="${permalink}">`
            + '<time datetime="2026-12-01T12:00:00Z">December 1</time></a><p>Verified API caption</p>'
            + `<figure data-post-media><img src="${image}"></figure></article></body></html>`,
            {headers: {'content-type': 'text/html'}}); },
          launchBrowser() { assert.fail('post integration fixtures must not launch a browser'); },
        });
        assert.deepEqual(upstream.data, upstream.posts);
        return upstream;
      }}});
      assert.equal(captures, 1); assert.ok(result.post, platform); assert.equal(result.post.id, id);
      assert.equal(result.post.text, 'Verified API caption'); assert.equal(result.post.publishedAt, '2026-12-01T12:00:00.000Z');
      assert.deepEqual(result.post.media, [{type: 'image', url: image, previewURL: null}]);
    });
  });

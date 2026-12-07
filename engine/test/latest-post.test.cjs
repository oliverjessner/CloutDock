'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const path = require('node:path');
const os = require('node:os');
const {runOperation, BridgeError} = require('../bridge.cjs');
const {POST_CAPABILITIES, supportsPosts, safeMediaURL, postIdentity, verifiedDate, selectLatestPost, enrichYouTubePost} = require('../latest-post.cjs');

const account = {id: 'latest-post-fixture', platform: 'x', url: 'https://x.com/example', useSession: false};
const request = {account, sessionDir: '/tmp/cloutdock-post-fixture'};
const fetchedAt = new Date('2026-12-06T12:00:00Z');
const post = (id = '123', changes = {}) => ({id, platform: 'x', url: `https://x.com/example/status/${id}`,
  rawUrl: `/example/status/${id}`, author: 'example', text: 'A plain-text post', publishedAt: null, media: [], source: 'link', ...changes});
const select = rows => selectLatestPost(account, {data: rows});
const youtubeAccount = {...account, platform: 'youtube', url: 'https://www.youtube.com/@example'};
const videoID = 'AbCdeF_12-3';
const youtubePost = (changes = {}) => ({id: videoID, platform: 'youtube', url: `https://www.youtube.com/watch?v=${videoID}`,
  rawUrl: `/watch?v=${videoID}`, author: 'example', text: 'Provided video title', publishedAt: null,
  media: [{type: 'image', url: 'https://i.ytimg.com/declared-card.jpg'}], source: 'embedded-json', ...changes});
const youtubePosts = (rows, current = youtubeAccount, changes = {}) => ({type: 'posts', data: rows, status: 200,
  requestedUrl: current.url, finalUrl: `${current.url}/videos`, ...changes});
const youtubeDetail = (rows, changes = {}) => ({type: 'posts', data: rows, status: 200,
  requestedUrl: `https://www.youtube.com/watch?v=${videoID}`, finalUrl: `https://www.youtube.com/watch?v=${videoID}`, ...changes});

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

test('YouTube channel posts preserve declared titles and previews while canonicalizing watch and Shorts identities', () => {
  for (const url of [`https://www.youtube.com/watch?v=${videoID}&feature=shared#tracking`, `https://www.youtube.com/shorts/${videoID}`]) {
    const result = selectLatestPost(youtubeAccount, youtubePosts([youtubePost({url}), youtubePost()]));
    assert.equal(result.id, videoID); assert.equal(result.url, `https://www.youtube.com/watch?v=${videoID}`);
    assert.equal(result.authorHandle, '@example'); assert.equal(result.source, 'embedded-json');
    assert.equal(result.title, 'Provided video title'); assert.equal(result.text, null); assert.equal(result.publishedAt, null);
    assert.deepEqual(result.media, [{type: 'image', url: 'https://i.ytimg.com/declared-card.jpg', previewURL: null}]);
  }
  const sparse = selectLatestPost(youtubeAccount, youtubePosts([youtubePost({text: null, media: []})]));
  assert.equal(sparse.title, null); assert.equal(sparse.text, null); assert.equal(sparse.publishedAt, null); assert.deepEqual(sparse.media, []);
  assert.equal(selectLatestPost(youtubeAccount, youtubePosts([])), null);
  const bounded = selectLatestPost(youtubeAccount, youtubePosts([youtubePost({text: 'a'.repeat(999) + '😀remaining'})]));
  assert.equal(bounded.title.length, 999, 'a bounded title cannot contain half of a surrogate pair');
});

test('YouTube channel posts require SDK provenance, matching account handles and validated video identities', () => {
  for (const changes of [{requestedUrl: undefined}, {finalUrl: undefined}, {finalUrl: 'https://www.youtube.com/@foreign/videos'},
    {finalUrl: 'https://www.youtube.com/@example/shorts'}, {requestedUrl: 'https://www.youtube.com/@foreign'}, {type: 'videos'}]) {
    assert.throws(() => selectLatestPost(youtubeAccount, youtubePosts([youtubePost()], youtubeAccount, changes)), {code: 'latest_post_failed'});
  }
  for (const changes of [{url: `https://www.youtube.com/embed/${videoID}`}, {url: `https://www.youtube-nocookie.com/embed/${videoID}`},
    {url: 'https://video.example/movie.mp4'}, {url: `https://www.youtube.com/watch?v=${videoID}&v=ZyXwvU_98-7`},
    {url: 'https://www.youtube.com/watch?v=short'}, {id: 'ZyXwvU_98-7'}, {author: 'foreign'}, {author: null}, {platform: 'x'}]) {
    assert.equal(selectLatestPost(youtubeAccount, youtubePosts([youtubePost(changes)])), null);
  }
  for (const status of [403, 429, 999]) assert.throws(() => selectLatestPost(youtubeAccount,
    youtubePosts([], youtubeAccount, {status})), {code: 'latest_post_blocked'});
  const unknownMedia = selectLatestPost(youtubeAccount, youtubePosts([youtubePost({media: [
    {type: 'image', url: 'https://i.ytimg.com.attacker.invalid/fake.jpg'}, {type: 'video', url: `https://www.youtube.com/watch?v=${videoID}`} ]})]));
  assert.deepEqual(unknownMedia.media, [], 'post wrappers and unknown image hosts cannot become playable media');
});

test('YouTube requested channel keys preserve channel-ID case, profile forms and decoded Unicode handles', () => {
  for (const [profile, key, author] of [['@example', '@example', 'example'], ['channel/UCCaseSensitiveID', 'channel/UCCaseSensitiveID', 'example'],
    ['c/example', 'c/example', 'example'], ['user/example', 'user/example', 'example'], ['@k%C3%B6ln', '@köln', 'köln']]) {
    const current = {...youtubeAccount, url: `https://www.youtube.com/${profile}`};
    assert.equal(selectLatestPost(current, youtubePosts([youtubePost({author})], current)).authorHandle, key);
  }
  for (const [profile, foreign] of [['channel/UCCaseSensitiveID', 'channel/uccasesensitiveid'],
    ['c/example', 'c/foreign'], ['user/example', 'user/foreign']]) {
    const current = {...youtubeAccount, url: `https://www.youtube.com/${profile}`};
    assert.throws(() => selectLatestPost(current, youtubePosts([youtubePost()], current,
      {finalUrl: `https://www.youtube.com/${foreign}/videos`})), {code: 'latest_post_failed'});
  }
  const opaque = {...youtubeAccount, url: 'https://www.youtube.com/channel/UCCaseSensitiveID'};
  assert.equal(selectLatestPost(opaque, youtubePosts([youtubePost()], opaque,
    {finalUrl: 'https://www.youtube.com/@foreign/videos'})), null, 'redirected handle and emitted author cannot conflict');
});

test('YouTube detail requests use rich extractPosts with at most one selected watch enrichment and unchanged session options', async () => {
  for (const useSession of [false, true]) {
    const calls = [];
    const result = await runOperation('fetch_latest_post', {...request, account: {...youtubeAccount, useSession}}, {api: {
      extractVideos() { assert.fail('YouTube details must use the rich post API'); },
      async extractPosts(url, options) {
        calls.push(url); assert.equal(options.insecure, false); assert.equal(options.timeout, 30_000);
        assert.equal('includeSelectors' in options, false, 'the purpose-built SDK requires its embedded metadata context');
        assert.equal('session' in options, useSession);
        if (useSession) { assert.equal(options.session, `cloutdock-${youtubeAccount.id}`); assert.equal(options.sessionDir, request.sessionDir); }
        return calls.length === 1 ? youtubePosts([youtubePost(), youtubePost({id: 'ZyXwvU_98-7', url: 'https://www.youtube.com/watch?v=ZyXwvU_98-7'})])
          : youtubeDetail([youtubePost({text: 'Actual watch description', publishedAt: '2026-12-01T10:00:00Z',
            media: [{type: 'image', url: 'https://i.ytimg.com/declared-watch.jpg'}]})]);
      },
    }});
    assert.deepEqual(calls, [youtubeAccount.url, `https://www.youtube.com/watch?v=${videoID}`]);
    assert.equal(result.post.title, 'Provided video title'); assert.equal(result.post.text, 'Actual watch description');
    assert.equal(result.post.publishedAt, '2026-12-01T10:00:00.000Z'); assert.equal(result.post.authorHandle, '@example');
    assert.equal(result.post.media[0].url, 'https://i.ytimg.com/declared-watch.jpg');
  }
  let followerCalls = 0;
  const followers = await runOperation('fetch', {...request, account: youtubeAccount}, {api: {
    extractPosts() { assert.fail('Follower refresh must not fetch posts'); },
    async extractSocialInsights() { followerCalls++; return {data: {platform: 'youtube', kind: 'channel', status: 'available',
      metrics: {subscribers: 123}, sources: {subscribers: {field: 'subscribers', approximate: false}}}}; },
  }});
  assert.equal(followerCalls, 1); assert.equal(followers.metric, 'subscribers'); assert.equal(followers.count, 123);
});

test('optional YouTube watch enrichment rejects foreign identities and keeps the verified channel card on failure', async () => {
  const discovery = youtubePosts([youtubePost()]);
  const candidate = selectLatestPost(youtubeAccount, discovery);
  const foreignID = 'ZyXwvU_98-7';
  for (const detail of [youtubeDetail([youtubePost({author: 'foreign'})]), youtubeDetail([youtubePost({id: foreignID})]),
    youtubeDetail([youtubePost()], {requestedUrl: `https://www.youtube.com/watch?v=${foreignID}`}),
    youtubeDetail([youtubePost()], {finalUrl: 'https://www.youtube.com/@example'}), youtubeDetail([], {status: 429}),
    {type: 'videos', data: []}]) assert.deepEqual(enrichYouTubePost(youtubeAccount, candidate, discovery, detail), candidate);
  const duplicateTitle = enrichYouTubePost(youtubeAccount, candidate, discovery,
    youtubeDetail([youtubePost({publishedAt: '2026-12-01', media: []})]));
  assert.equal(duplicateTitle.text, null); assert.equal(duplicateTitle.publishedAt, null);
  assert.deepEqual(duplicateTitle.media, candidate.media);
  for (const failure of [new Error('PRIVATE watch details'), Object.assign(new Error('PRIVATE'), {status: 999})]) {
    let calls = 0;
    const result = await runOperation('fetch_latest_post', {...request, account: youtubeAccount}, {api: {async extractPosts() {
      if (++calls === 1) return discovery;
      throw failure;
    }}});
    assert.equal(calls, 2); assert.deepEqual(result.post, candidate);
  }
});

test('YouTube cancellation and overall deadline during optional watch metadata propagate instead of returning stale success', async () => {
  for (const [reason, code] of [['cancelled', 'cancelled'], ['deadline', 'latest_post_timeout']]) {
    const controller = new AbortController(); let calls = 0;
    await assert.rejects(runOperation('fetch_latest_post', {...request, account: youtubeAccount}, {signal: controller.signal,
      api: {async extractPosts() {
        if (++calls === 1) return youtubePosts([youtubePost()]);
        controller.abort(new BridgeError(reason, 'PRIVATE optional metadata failure'));
        return new Promise(() => {});
      }}}), {code});
    assert.equal(calls, 2);
  }
});

test('TikTok captures without an eligible own post are unavailable rather than a verified empty account', async () => {
  const current = {...account, platform: 'tiktok', url: 'https://www.tiktok.com/@example'};
  for (const rows of [[], [{...post(), platform: 'tiktok', url: 'https://www.tiktok.com/@foreign/video/123', author: 'foreign'}]]) {
    let calls = 0;
    await assert.rejects(runOperation('fetch_latest_post', {...request, account: {...current, useSession: true}}, {api: {async extractPosts(_url, options) {
      calls++; assert.equal(options.session, `cloutdock-${current.id}`); assert.equal(options.sessionDir, request.sessionDir);
      return {type: 'posts', status: 200, requestedUrl: current.url, finalUrl: current.url, data: rows};
    }}}), failure => failure.code === 'latest_post_unavailable' && !failure.message.includes('foreign'));
    assert.equal(calls, 1, 'unavailable content must not trigger unproven video or access retries');
  }
});

let fetchary;
try { fetchary = require('fetchary'); } catch (error) { if (error.code !== 'MODULE_NOT_FOUND') throw error; }
const installedAPI = {skip: fetchary ? false : 'Run npm ci to install Fetchary for its public post API integration check.'};
const youtubeChannelID = 'UC' + 'A'.repeat(22);
const youtubeCard = (id = videoID, changes = {}) => ({videoRenderer: {videoId: id, title: {simpleText: 'Actual channel title'},
  thumbnail: {thumbnails: [{url: 'https://i.ytimg.com/declared-card.jpg', width: 1280, height: 720}]},
  navigationEndpoint: {watchEndpoint: {videoId: id}, commandMetadata: {webCommandMetadata: {url: `/watch?v=${id}`}}},
  shortBylineText: {runs: [{text: 'Example', navigationEndpoint: {browseEndpoint: {browseId: youtubeChannelID, canonicalBaseUrl: '/@example'}}}]}, ...changes}});
function youtubeChannelPayload(profile = '@example', cards = [youtubeCard()]) {
  return {metadata: {channelMetadataRenderer: {externalId: youtubeChannelID,
    channelUrl: `https://www.youtube.com/channel/${youtubeChannelID}`, vanityChannelUrl: 'https://www.youtube.com/@example',
    ownerUrls: ['https://www.youtube.com/@example', `https://www.youtube.com/${profile}`]}},
  contents: {twoColumnBrowseResultsRenderer: {tabs: [{tabRenderer: {selected: true,
    endpoint: {commandMetadata: {webCommandMetadata: {url: `/${profile}/videos`}}, browseEndpoint: {browseId: youtubeChannelID}},
    content: {richGridRenderer: {contents: cards.map(content => ({richItemRenderer: {content}}))}}}}]}}};
}
function youtubePlayerPayload(changes = {}) {
  return {playabilityStatus: {status: 'OK'}, videoDetails: {videoId: videoID, channelId: youtubeChannelID,
    title: 'Actual channel title', shortDescription: 'Actual watch description',
    thumbnail: {thumbnails: [{url: 'https://i.ytimg.com/declared-watch.jpg', width: 1280, height: 720}]}},
    microformat: {playerMicroformatRenderer: {externalVideoId: videoID, externalChannelId: youtubeChannelID,
      canonicalUrl: `https://www.youtube.com/watch?v=${videoID}`, ownerProfileUrl: youtubeAccount.url,
      publishDate: '2026-12-01T10:00:00Z', ...changes}}};
}
function youtubeFixtureAPI(channel, player, targets = []) {
  return {async extractPosts(url, options) {
    return fetchary.extractPosts(url, {...options, mode: 'http',
      lookup: async host => { assert.equal(host, 'www.youtube.com'); return [{address: '93.184.216.34', family: 4}]; },
      fetch: async target => { targets.push(target); const payload = target.includes('/watch?') ? player : channel;
        return new Response(`<html><body><script type="application/json">${JSON.stringify(payload)}</script></body></html>`,
          {headers: {'content-type': 'text/html'}}); },
      launchBrowser() { assert.fail('YouTube public API fixtures must not launch a browser'); },
    });
  }};
}

test('the installed rich YouTube API captures the Videos tab and exposes actual title, description, absolute date and preview', installedAPI, async () => {
  const channel = youtubeChannelPayload();
  channel.contents.twoColumnBrowseResultsRenderer.tabs[0].tabRenderer.content.richGridRenderer.contents.push({
    richItemRenderer: {content: youtubeCard('ZyXwvU_98-7', {shortBylineText: {runs: [{text: 'Foreign', navigationEndpoint: {
      browseEndpoint: {browseId: 'UC' + 'B'.repeat(22), canonicalBaseUrl: '/@foreign'}}}]}})}});
  channel.recommendations = youtubeCard('XyZabC_12-3');
  const targets = [];
  const result = await runOperation('fetch_latest_post', {...request, account: youtubeAccount},
    {api: youtubeFixtureAPI(channel, youtubePlayerPayload(), targets)});
  assert.deepEqual(targets, [`${youtubeAccount.url}/videos`, `https://www.youtube.com/watch?v=${videoID}`]);
  assert.equal(result.post.id, videoID); assert.equal(result.post.title, 'Actual channel title');
  assert.equal(result.post.text, 'Actual watch description'); assert.equal(result.post.publishedAt, '2026-12-01T10:00:00.000Z');
  assert.deepEqual(result.post.media, [{type: 'image', url: 'https://i.ytimg.com/declared-watch.jpg', previewURL: null}]);
});

test('the installed YouTube API proves opaque and legacy channel aliases rather than requiring an unavailable public alias field', installedAPI, async () => {
  for (const profile of [`channel/${youtubeChannelID}`, 'c/old-name', 'user/old-name']) {
    const current = {...youtubeAccount, url: `https://www.youtube.com/${profile}`};
    const targets = [];
    const result = await runOperation('fetch_latest_post', {...request, account: current},
      {api: youtubeFixtureAPI(youtubeChannelPayload(profile), youtubePlayerPayload(), targets)});
    assert.equal(result.post.authorHandle, profile); assert.equal(result.post.title, 'Actual channel title');
    assert.equal(result.post.text, 'Actual watch description'); assert.equal(targets.length, 2);
  }
  const foreign = youtubeChannelPayload(`channel/${youtubeChannelID}`);
  foreign.metadata.channelMetadataRenderer.externalId = 'UC' + 'B'.repeat(22);
  const result = await runOperation('fetch_latest_post', {...request, account: {...youtubeAccount,
    url: `https://www.youtube.com/channel/${youtubeChannelID}`}}, {api: youtubeFixtureAPI(foreign, youtubePlayerPayload())});
  assert.equal(result.post, null, 'contradictory owner metadata must not become an owned post');
});

test('the installed YouTube API keeps unknown calendar dates unknown and ignores foreign optional watch ownership', installedAPI, async () => {
  const calendar = await runOperation('fetch_latest_post', {...request, account: youtubeAccount},
    {api: youtubeFixtureAPI(youtubeChannelPayload(), youtubePlayerPayload({publishDate: '2026-12-01'}))});
  assert.equal(calendar.post.publishedAt, null); assert.equal(calendar.post.title, 'Actual channel title');
  const foreign = youtubePlayerPayload({ownerProfileUrl: 'https://www.youtube.com/@foreign'});
  const result = await runOperation('fetch_latest_post', {...request, account: youtubeAccount},
    {api: youtubeFixtureAPI(youtubeChannelPayload(), foreign)});
  assert.equal(result.post.title, 'Actual channel title'); assert.equal(result.post.text, null);
  assert.equal(result.post.media[0].url, 'https://i.ytimg.com/declared-card.jpg');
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

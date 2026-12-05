'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const {BridgeError, runOperation, normalizeInsight, normalizeRepositoryInsight} = require('../bridge.cjs');
const {canonicalRepositoryURL, validateRepository} = require('../github-repositories.cjs');

const account = {id: 'account-fixture', platform: 'github', url: 'https://github.com/example', useSession: false};
const repository = {id: 'repository-fixture', accountId: account.id, url: 'https://github.com/example/project'};
const request = {account, sessionDir: '/tmp/cloutdock-repository-fixture'};
const repositoryRequest = {repository, sessionDir: request.sessionDir};
const date = new Date('2026-12-05T12:00:00Z');
const insight = (changes = {}) => ({data: {platform: 'github', kind: 'repository', url: repository.url, status: 'available',
  metrics: {stars: 37, forks: 3}, sources: {stars: {field: 'repository.stars', approximate: false}}, ...changes}});
const row = (id = 123, name = 'Project', changes = {}) => ({id, name, owner: {login: 'Example'},
  html_url: `https://github.com/Example/${name}`, private: false, fork: false, archived: false, stargazers_count: 37, ...changes});
const response = (rows, headers = {}, status = 200) => new Response(JSON.stringify(rows), {status, headers: {'content-type': 'application/json', ...headers}});
const pageURL = page => `https://api.github.com/users/example/repos?type=owner&sort=full_name&direction=asc&per_page=100&page=${page}`;
const noAPI = {extractSocialInsights() { assert.fail('discovery must never use Fetchary to fabricate measurements'); }};

test('repository identity canonicalizes case, clone suffixes, query parameters and fragments', () => {
  for (const url of ['https://GitHub.com/Example/Project', 'https://www.github.com/example/PROJECT.git/?tab=readme#x',
    ' https://github.com/example/Project/ ']) assert.equal(canonicalRepositoryURL(url), repository.url);
  assert.equal(validateRepository({...repository, url: 'https://github.com/EXAMPLE/Project.git'}).url, repository.url);
  assert.equal(canonicalRepositoryURL('https://github.com/example/.github'), 'https://github.com/example/.github');
});

test('repository validation rejects non-repositories, credentials, ports and encoded path ambiguity before extraction', async () => {
  const invalid = ['https://github.com/example', 'https://github.com/example/project/issues', 'https://github.com/login/project',
    'http://github.com/example/project', 'https://github.com.attacker.invalid/example/project',
    'https://secret@github.com/example/project', 'https://github.com:443/example/project',
    'https://github.com/example/project%2fother', 'https://github.com/example/%2e%2e',
    'https://github.com/example/../project', 'https://github.com/example/a%5cb', 'https://github.com/example/a%00b',
    'https://github.com/example/.git', 'https://github.com/example/-/extra'];
  for (const url of invalid) {
    await assert.rejects(runOperation('fetch_repository', {...repositoryRequest, repository: {...repository, url}},
      {api: {extractSocialInsights() { assert.fail(url); }}}), {code: 'invalid_repository'}, url);
  }
  for (const changes of [{id: '../../unsafe'}, {accountId: ''}, {accountId: null}]) {
    assert.throws(() => validateRepository({...repository, ...changes}), {code: 'invalid_repository'});
  }
});

test('repository results use only Fetchary stars and retain a true zero with its precision', () => {
  const result = normalizeRepositoryInsight(repository, insight({metrics: {followers: 900, stars: 0, forks: 7}}), date);
  assert.equal(result.type, 'repository_result');
  assert.equal(result.accountId, account.id);
  assert.equal(result.repositoryId, repository.id);
  assert.equal(result.count, 0);
  assert.equal(result.metric, 'stars');
  assert.equal(result.approximate, false);
  assert.equal(result.source, 'repository.stars');
  assert.equal(result.fetchedAt, date.toISOString());
  assert.equal(normalizeInsight(account, insight()).count, null, 'repository stars cannot become account followers');
});

test('missing, fractional, negative and unsafe star counts remain unavailable instead of zero', () => {
  for (const stars of [null, undefined, -1, 1.5, '37', Number.MAX_SAFE_INTEGER + 1, NaN]) {
    const result = normalizeRepositoryInsight(repository, insight({metrics: {stars, forks: 9, followers: 42}}));
    assert.equal(result.count, null);
    assert.equal(result.approximate, null);
  }
  assert.equal(normalizeRepositoryInsight(repository, {}).status, 'extraction_error');
});

test('wrong entity, platform, URL and blocked output cannot produce repository measurements', () => {
  for (const changes of [{platform: 'instagram'}, {kind: 'profile'}, {url: 'https://github.com/other/project'},
    {url: undefined}, {url: 'https://attacker.invalid/example/project'}, {status: 'blocked'}, {unavailable: {stars: 'identity_mismatch'}}]) {
    assert.equal(normalizeRepositoryInsight(repository, insight(changes)).count, null);
  }
});

test('rounded and unknown-precision star results preserve precision instead of becoming exact', () => {
  for (const approximate of [true, null, undefined]) {
    const result = normalizeRepositoryInsight(repository, insight({sources: {stars: {field: 'repository.stars', approximate}}}));
    assert.equal(result.count, 37);
    assert.equal(result.approximate, approximate === true ? true : null);
  }
});

test('repository extraction shares the configured bounded worker lifecycle without account cookies', async () => {
  const controller = new AbortController();
  const launchBrowser = () => {};
  let observed;
  const result = await runOperation('fetch_repository', repositoryRequest, {signal: controller.signal, launchBrowser, now: () => date,
    api: {async extractSocialInsights(url, options) { observed = {url, options}; return insight(); }}});
  assert.equal(result.count, 37);
  assert.equal(observed.url, repository.url);
  assert.equal(observed.options.mode, 'auto');
  assert.equal(observed.options.consent, 'reject');
  assert.equal(observed.options.insecure, false);
  assert.equal(observed.options.timeout, 30_000);
  assert.equal(observed.options.cacheTtlMs, 0);
  assert.equal(observed.options.signal, controller.signal);
  assert.equal(observed.options.launchBrowser, launchBrowser);
  assert.equal('session' in observed.options, false);
  assert.equal('sessionDir' in observed.options, false);
});

test('an individual extraction failure returns a null measurement and does not prevent subsequent repositories', async () => {
  const api = {async extractSocialInsights(url) {
    if (url === repository.url) throw Object.assign(new Error('private upstream content'), {code: 'ETIMEDOUT'});
    return insight({url});
  }};
  const failed = await runOperation('fetch_repository', repositoryRequest, {api});
  assert.equal(failed.count, null); assert.equal(failed.reason, 'timeout');
  assert.equal(JSON.stringify(failed).includes('private upstream content'), false);
  const next = await runOperation('fetch_repository', {...repositoryRequest,
    repository: {...repository, id: 'another-repo', url: 'https://github.com/example/another'}}, {api});
  assert.equal(next.count, 37);
});

test('public discovery follows validated pagination with no authorization and keeps selection-only fork metadata', async () => {
  const calls = [];
  const result = await runOperation('discover_repositories', request, {api: noAPI, fetchImpl: async (url, options) => {
    calls.push(url);
    assert.equal(options.credentials, 'omit');
    assert.equal(options.redirect, 'error');
    assert.equal(Object.keys(options.headers).some(key => /authorization|cookie/i.test(key)), false);
    assert.equal(options.headers.Accept, 'application/vnd.github+json');
    return calls.length === 1 ? response([row()], {link: `<${pageURL(2)}>; rel="next", <${pageURL(2)}>; rel="last"`})
      : response([row(124, 'Fork', {fork: true, archived: true})]);
  }});
  assert.deepEqual(calls, [pageURL(1), pageURL(2)]);
  assert.equal(result.type, 'repositories'); assert.equal(result.accountId, account.id);
  assert.equal(result.repositories.length, 2);
  assert.deepEqual(result.repositories[0], {githubID: '123', owner: 'Example', name: 'Project', url: repository.url,
    stars: 37, fork: false, archived: false});
  assert.equal(result.repositories[1].fork, true); assert.equal(result.repositories[1].archived, true);
  assert.equal('fetchedAt' in result.repositories[0], false, 'discovery must not seed measurement history');
});

test('discovery deduplicates stable GitHub IDs and notices a rename without duplicating repositories', async () => {
  let page = 0;
  const result = await runOperation('discover_repositories', request, {api: noAPI, fetchImpl: async () =>
    ++page === 1 ? response([row()], {link: `<${pageURL(2)}>; rel="next"`}) : response([row(123, 'Renamed')])});
  assert.equal(result.repositories.length, 1);
  assert.equal(result.repositories[0].githubID, '123');
  assert.equal(result.repositories[0].url, 'https://github.com/example/renamed');
});

test('discovery represents empty lists and missing star metadata without inventing zero', async () => {
  const empty = await runOperation('discover_repositories', request, {api: noAPI, fetchImpl: async () => response([])});
  assert.deepEqual(empty.repositories, []);
  const missing = await runOperation('discover_repositories', request, {api: noAPI,
    fetchImpl: async () => response([row(123, 'Project', {stargazers_count: undefined})])});
  assert.equal(missing.repositories[0].stars, null);
});

test('rate limits are actionable and partial discovery results are never returned', async () => {
  for (const [status, headers] of [[429, {}], [403, {'x-ratelimit-remaining': '0'}], [403, {'retry-after': '60'}]]) {
    let page = 0;
    await assert.rejects(runOperation('discover_repositories', request, {api: noAPI, fetchImpl: async () =>
      ++page === 1 ? response([row()], {link: `<${pageURL(2)}>; rel="next"`}) : response({}, headers, status)}), {code: 'github_rate_limited'});
    assert.equal(page, 2);
  }
  let requests = 0;
  await assert.rejects(runOperation('discover_repositories', request, {api: noAPI, fetchImpl: async () => {
    requests++; return response([row()], {link: `<${pageURL(2)}>; rel="next"`, 'x-ratelimit-remaining': '0'});
  }}), {code: 'github_rate_limited'});
  assert.equal(requests, 1);
});

test('pagination cannot escape GitHub, switch account, repeat pages, or change public discovery semantics', async () => {
  for (const next of ['https://attacker.invalid/users/example/repos?page=2', pageURL(2).replace('example', 'another'),
    pageURL(1), pageURL(2).replace('type=owner', 'type=all'), `${pageURL(2)}&page=3`, `${pageURL(2)}#fragment`]) {
    let calls = 0;
    await assert.rejects(runOperation('discover_repositories', request, {api: noAPI,
      fetchImpl: async () => { calls++; return response([row()], {link: `<${next}>; rel="next"`}); }}), {code: 'github_discovery_failed'});
    assert.equal(calls, 1);
  }
  await assert.rejects(runOperation('discover_repositories', request, {api: noAPI,
    fetchImpl: async () => response([row()], {link: 'malformed next page'})}), {code: 'github_discovery_failed'});
});

test('oversized discoveries fail explicitly instead of presenting a truncated selection', async () => {
  let calls = 0;
  await assert.rejects(runOperation('discover_repositories', request, {api: noAPI, fetchImpl: async () => {
    const page = ++calls;
    return response(Array.from({length: 100}, (_, index) => row(page * 100 + index, `Project-${page}-${index}`)),
      {link: `<${pageURL(page + 1)}>; rel="next"`});
  }}), {code: 'github_discovery_limit'});
  assert.equal(calls, 10);
});

test('malformed, private or foreign repository records and oversized bodies are rejected', async () => {
  for (const value of [{}, [null], [row(123, 'Project', {private: true})],
    [row(123, 'Project', {owner: {login: 'other'}})], [row(123, 'Project', {html_url: 'https://github.com/example/different'})],
    [row(Number.MAX_SAFE_INTEGER + 1)], [row(123, 'Project', {fork: 'false'})]]) {
    await assert.rejects(runOperation('discover_repositories', request, {api: noAPI, fetchImpl: async () => response(value)}), {code: 'github_discovery_failed'});
  }
  await assert.rejects(runOperation('discover_repositories', request, {api: noAPI,
    fetchImpl: async () => new Response(' '.repeat(2 * 1024 * 1024 + 1))}), {code: 'github_discovery_failed'});
});

test('discovery rejects non-GitHub parents before network access and propagates cancellation', async () => {
  await assert.rejects(runOperation('discover_repositories', {...request,
    account: {...account, platform: 'instagram', url: 'https://instagram.com/example'}},
  {api: noAPI, fetchImpl() { assert.fail('wrong platform must not request GitHub'); }}), {code: 'invalid_repository'});
  const controller = new AbortController();
  const error = new BridgeError('cancelled', 'cancelled fixture');
  controller.abort(error);
  await assert.rejects(runOperation('discover_repositories', request, {api: noAPI, signal: controller.signal,
    fetchImpl() { assert.fail('cancelled discovery must not request GitHub'); }}), error);
});

test('ordinary HTTP errors, malformed JSON and network failures remain safe discovery failures', async () => {
  for (const fetchImpl of [async () => response({}, {}, 404), async () => response({}, {}, 403),
    async () => new Response('{not json}'), async () => { throw new Error('untrusted private diagnostics'); }]) {
    await assert.rejects(runOperation('discover_repositories', request, {api: noAPI, fetchImpl}), error =>
      error.code === 'github_discovery_failed' && !error.message.includes('untrusted'));
  }
});

let fetchary;
try { fetchary = require('fetchary'); } catch (error) { if (error.code !== 'MODULE_NOT_FOUND') throw error; }
test('the actual installed Fetchary API extracts exact and rounded repository star counters',
  {skip: fetchary ? false : 'Run npm ci to install Fetchary for its public API integration check.'}, async () => {
    for (const [markup, expected, approximate] of [['37', 37, false], ['1.2k', 1200, true]]) {
      let captures = 0;
      const actual = await runOperation('fetch_repository', repositoryRequest, {api: {extractSocialInsights(url, options) {
        return fetchary.extractSocialInsights(url, {...options,
          lookup: async host => { assert.equal(host, 'github.com'); return [{address: '93.184.216.34', family: 4}]; },
          fetch: async target => { captures++; assert.equal(target, repository.url); return new Response(
            `<html><head><link rel="canonical" href="${repository.url}"></head><body>`
            + `<a href="/example/project/stargazers"><span class="Counter">${markup}</span></a></body></html>`,
            {headers: {'content-type': 'text/html'}}); },
          launchBrowser() { assert.fail('hermetic repository HTML must not launch a browser'); },
        });
      }}});
      assert.equal(captures, 1);
      assert.equal(actual.count, expected);
      assert.equal(actual.approximate, approximate);
      assert.equal(actual.source, 'repository.stars');
    }
  });

test('the installed Fetchary API extracts exact stars from the current GitHub React sidebar',
  {skip: fetchary ? false : 'Run npm ci to install Fetchary for its public API integration check.'}, async () => {
    const sidebarAbout = {ownerLogin: 'example', repoName: 'project', stargazerCount: 37,
      forksCount: 0, canOpenStargazersAndWatchers: false, stargazersPath: '/example/project/stargazers',
      forkNetworkPath: '/example/project/forks'};
    const embedded = {payload: {codeViewRepoRoute: {overview: {sidebarAboutData: sidebarAbout}}, sidebarAbout}};
    let upstream;
    const result = await runOperation('fetch_repository', repositoryRequest, {api: {async extractSocialInsights(url, options) {
      upstream = await fetchary.extractSocialInsights(url, {...options, mode: 'http',
        lookup: async () => [{address: '93.184.216.34', family: 4}],
        fetch: async () => new Response(`<html><head><link rel="canonical" href="${repository.url}"></head><body>`
          + `<react-app app-name="code-view"><script type="application/json" data-target="react-app.embeddedData">${JSON.stringify(embedded)}</script></react-app>`
          + '<a href="/example/project/forks"><span class="Counter">0</span></a></body></html>',
        {headers: {'content-type': 'text/html'}}),
        launchBrowser() { assert.fail('the current React fixture must remain hermetic'); },
      });
      return upstream;
    }}});
    assert.equal(upstream.data.platform, 'github');
    assert.equal(upstream.data.kind, 'repository');
    assert.equal(upstream.data.metrics.stars, sidebarAbout.stargazerCount,
      'the installed dependency must support current GitHub markup, not merely legacy anchor fixtures');
    assert.equal(upstream.data.sources.stars.approximate, false);
    assert.equal(Object.hasOwn(upstream.data.unavailable, 'stars'), false);
    assert.equal(result.count, sidebarAbout.stargazerCount);
    assert.equal(result.approximate, false);
    assert.equal(result.reason, null);
    assert.equal(result.source, upstream.data.sources.stars.field);
  });

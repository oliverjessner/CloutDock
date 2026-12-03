'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { createLinkedInCookieState } = require('../linkedin-cookie-state.cjs');

const profile = 'https://www.linkedin.com/in/example';
const moment = Date.parse('2026-12-03T12:00:00Z');
const cookie = (changes = {}) => ({ name: 'li_at', value: 'original-secret', domain: 'linkedin.com', hostOnly: false,
  path: '/', secure: true, expires: null, ...changes });
const headers = (...values) => new Headers(values.map(value => ['set-cookie', value]));
const create = (cookies = [cookie()], options = {}) => createLinkedInCookieState(cookies, profile, { now: () => moment, ...options });

test('cookie rotation replaces the matching identity only in memory', () => {
  const original = [cookie(), cookie({ name: 'JSESSIONID', value: '"session-secret"' })];
  const before = structuredClone(original), state = create(original);
  assert.deepEqual(state.apply(profile, headers('li_at=rotated-secret; Domain=.linkedin.com; Path=/; Secure',
    'liap=true; Domain=.linkedin.com; Path=/; Secure')), { authInvalidated: false });
  assert.equal(state.header(profile), 'li_at=rotated-secret; JSESSIONID="session-secret"; liap=true');
  assert.deepEqual(original, before);
  original[0].value = 'changed-after-creation';
  assert.equal(state.header(profile).includes('changed-after-creation'), false);
});

test('explicit deletion or empty authentication requests reauthentication without clearing other cookies', () => {
  for (const update of ['li_at=; Domain=.linkedin.com; Path=/; Max-Age=0; Secure',
    'li_at=expired; Domain=.linkedin.com; Path=/; Expires=Wed, 21 Oct 2015 07:28:00 GMT; Secure',
    'li_at=""; Domain=.linkedin.com; Path=/; Secure']) {
    const state = create([cookie(), cookie({ name: 'lidc', value: 'route-secret' })]);
    assert.deepEqual(state.apply(profile, headers(update)), { authInvalidated: true });
    assert.equal(state.header(profile), 'lidc=route-secret');
  }
});

test('Max-Age takes precedence over Expires and stored expirations track the supplied clock', () => {
  let clock = moment;
  const state = create([], { now: () => clock });
  assert.deepEqual(state.apply(profile, headers('li_at=fresh; Domain=linkedin.com; Path=/; Secure; Max-Age=60; Expires=Wed, 21 Oct 2015 07:28:00 GMT')), { authInvalidated: false });
  clock += 59_000;
  assert.equal(state.header(profile), 'li_at=fresh');
  clock += 1000;
  assert.equal(state.header(profile), '');
  const deleted = create();
  assert.deepEqual(deleted.apply(profile, headers('li_at=old; Domain=linkedin.com; Path=/; Secure; Max-Age=-1; Expires=Thu, 01 Jan 2099 00:00:00 GMT')), { authInvalidated: true });
});

test('domain and path identities prevent unrelated cookie deletions from removing valid authentication', () => {
  const state = create();
  assert.deepEqual(state.apply(profile, headers('li_at=; Path=/; Max-Age=0; Secure',
    'li_at=; Domain=linkedin.com; Path=/other; Max-Age=0; Secure')), { authInvalidated: false });
  assert.equal(state.header(profile), 'li_at=original-secret');
  state.apply(profile, headers('li_at=host-secret; Path=/; Secure'));
  assert.deepEqual(state.apply(profile, headers('li_at=; Domain=linkedin.com; Path=/; Max-Age=0; Secure')), { authInvalidated: false });
  assert.equal(state.header(profile), 'li_at=host-secret');
  assert.deepEqual(state.apply(profile, headers('li_at=; Path=/; Max-Age=0; Secure')), { authInvalidated: true });
});

test('a later replacement in the same response prevents an obsolete deletion from invalidating authentication', () => {
  const state = create();
  assert.deepEqual(state.apply(profile, headers('li_at=; Domain=linkedin.com; Path=/; Max-Age=0; Secure',
    'li_at=new-secret; Domain=linkedin.com; Path=/; Secure')), { authInvalidated: false });
  assert.equal(state.header(profile), 'li_at=new-secret');
});

test('default paths, path boundaries, quoted values and comma-bearing Expires follow cookie semantics', () => {
  const state = create([]);
  state.apply(profile, headers('JSESSIONID="quoted-secret"; Secure',
    'route=root; Path=/; Expires=Thu, 03 Dec 2026 13:00:00 GMT; Secure',
    'route=profile; Path=/in/example; Secure'));
  assert.equal(state.header(profile), 'route=profile; JSESSIONID="quoted-secret"; route=root');
  assert.equal(state.header('https://www.linkedin.com/in/another'), 'JSESSIONID="quoted-secret"; route=root');
  assert.equal(state.header('https://www.linkedin.com/inside'), 'route=root');
  assert.equal(state.header('https://www.linkedin.com/'), 'route=root');
});

test('cookies never cross hosts, credentials, nonstandard ports or HTTPS downgrades', () => {
  const state = create();
  for (const url of ['http://www.linkedin.com/in/example', 'https://linkedin.com/in/example',
    'https://other.linkedin.com/in/example', 'https://www.linkedin.com.secret.example/in/example',
    'https://www.linkedin.com:8443/in/example', 'https://secret@www.linkedin.com/in/example', 'not-a-url']) {
    assert.equal(state.header(url), '');
    assert.deepEqual(state.apply(url, headers('li_at=; Domain=linkedin.com; Path=/; Max-Age=0')), { authInvalidated: false });
  }
  assert.equal(state.header(profile), 'li_at=original-secret');
  assert.equal(state.header('https://www.linkedin.com:443/in/example'), 'li_at=original-secret');
});

test('unrelated domains, public suffixes, partitioned cookies and malformed values are ignored', () => {
  const state = create();
  const ignored = [
    'li_at=bad; Domain=secret.example; Path=/', 'li_at=bad; Domain=com; Path=/',
    'li_at=bad; Domain=other.linkedin.com; Path=/', 'li_at=bad; Domain=..linkedin.com; Path=/',
    'li_at=bad; Partitioned; Domain=linkedin.com; Path=/', 'li_at=bad value; Domain=linkedin.com; Path=/',
    'li_at="unterminated; Domain=linkedin.com; Path=/', 'bad,name=secret; Path=/',
    `li_at=${'x'.repeat(4096)}; Domain=linkedin.com; Path=/`,
  ];
  assert.deepEqual(state.apply(profile, headers(...ignored)), { authInvalidated: false });
  assert.equal(state.header(profile), 'li_at=original-secret');
  assert.deepEqual(state.apply(profile, { getSetCookie: () => ['li_at=secret\r\nvalue; Path=/'] }), { authInvalidated: false });
  assert.deepEqual(state.apply(profile, { getSetCookie() { throw new Error('secret'); } }), { authInvalidated: false });
  assert.equal(create([cookie({ value: 'secret\n' })]).header(profile), '');
});

test('cookie prefixes and finite storage limits are enforced', () => {
  const state = create([]);
  state.apply(profile, headers('__Secure-bad=secret; Path=/', '__Host-domain=secret; Domain=linkedin.com; Path=/; Secure',
    '__Host-path=secret; Path=/in; Secure', '__Host-valid=secret; Path=/; Secure'));
  assert.equal(state.header(profile), '__Host-valid=secret');
  const full = create(Array.from({ length: 3000 }, (_, index) => cookie({ name: `c${index}`, value: 'value' })));
  full.apply(profile, headers('extra=secret; Path=/; Secure', 'c1=replacement; Domain=linkedin.com; Path=/; Secure'));
  assert.equal(full.header(profile).includes('extra='), false);
  assert.equal(full.header(profile).includes('c1=replacement'), true);
  assert.throws(() => create(Array(3001).fill(cookie())), { message: 'Invalid LinkedIn cookie state.' });
});

test('browser-managed cookies survive until a relevant server update replaces their name', () => {
  const state = create();
  const browser = 'li_at=browser-secret; js_cookie=javascript-secret; JSESSIONID="browser-session"';
  assert.equal(state.header(profile, browser), browser);
  state.apply(profile, headers('li_at=rotated-secret; Domain=linkedin.com; Path=/; Secure'));
  assert.equal(state.header(profile, browser), 'js_cookie=javascript-secret; JSESSIONID="browser-session"; li_at=rotated-secret');
  assert.equal(state.header(profile), 'li_at=rotated-secret');
});

test('stale incoming headers cannot resurrect cookies explicitly removed by a server response', () => {
  const state = create([cookie(), cookie({ name: 'liap', value: 'true' })]);
  assert.deepEqual(state.apply(profile, headers('li_at=; Domain=linkedin.com; Path=/; Max-Age=0; Secure',
    'liap=; Domain=linkedin.com; Path=/; Max-Age=0; Secure')), { authInvalidated: true });
  assert.equal(state.header(profile, 'li_at=old-secret; liap=true; js_cookie=kept'), 'js_cookie=kept');
});

test('path-scoped changes preserve unrelated browser routes and retain baseline cookies at other matching scopes', () => {
  const state = create([cookie(), cookie({ value: 'specific-secret', path: '/in/example' })]);
  state.apply(profile, headers('li_at=rotated-root; Domain=linkedin.com; Path=/; Secure',
    'route=profile-only; Path=/in/example; Secure'));
  assert.equal(state.header(profile, 'li_at=stale; route=browser; js=kept'),
    'js=kept; li_at=specific-secret; route=profile-only; li_at=rotated-root');
  assert.equal(state.header('https://www.linkedin.com/feed', 'li_at=stale; route=browser; js=kept'),
    'route=browser; js=kept; li_at=rotated-root');
  const pathOnly = create([]);
  pathOnly.apply(profile, headers('route=profile-only; Path=/in/example; Secure'));
  assert.equal(pathOnly.header('https://www.linkedin.com/in/another', 'route=browser; js=kept'), 'route=browser; js=kept');
});

test('browser header merging validates pairs and retains exact host restrictions', () => {
  const state = create();
  assert.equal(state.header(profile, 'valid=kept; broken; bad name=secret; newline=secret\n; quoted="kept"'), 'valid=kept; quoted="kept"');
  assert.equal(state.header('http://www.linkedin.com/in/example', 'js=secret'), '');
  assert.equal(state.header('https://other.linkedin.com/in/example', 'js=secret'), '');
  assert.equal(state.header(profile, ''), '');
});

test('observed deletion descriptors remain bounded across responses', () => {
  const state = create([]);
  state.apply(profile, headers(...Array.from({ length: 3000 }, (_, index) => `old${index}=; Path=/; Max-Age=0; Secure`)));
  state.apply(profile, headers('extra=ignored; Path=/; Secure'));
  assert.equal(state.header(profile), '');
  assert.equal(state.header(profile, 'old2999=stale; js=kept'), 'js=kept');
});

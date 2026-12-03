'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { knownErrorDetail } = require('../error-details.cjs');

test('known fixed Fetchary messages produce stable details', () => {
  for (const [message, detail] of [
    ['too many redirects', 'redirect_limit'],
    ['response exceeds maxResponseBytes', 'response_size_limit'],
    ['fetch returned an invalid response', 'invalid_response'],
    ['request timed out', 'request_timeout'],
    ['DNS lookup timed out', 'dns_timeout'],
    ['browser capture timed out', 'browser_timeout'],
  ]) assert.equal(knownErrorDetail(new Error(message)), detail);
});

test('messages must match exactly and URL-bearing wrappers do not reveal details', () => {
  const cause = new Error('too many redirects');
  const wrapper = new Error('could not fetch https://secret.example/private?token=secret: too many redirects', { cause });
  assert.equal(knownErrorDetail(wrapper), undefined);
  assert.equal(knownErrorDetail(wrapper.cause), 'redirect_limit');
  for (const message of [
    'too many redirects: secret', 'Too many redirects', ' too many redirects',
    'response exceeds maxResponseBytes\nsecret cookie', 'request timed out ',
    'browser capture timed out: https://secret.example',
  ]) assert.equal(knownErrorDetail(new Error(message)), undefined);
});

test('known parser and decompression codes reveal categories instead of raw codes or messages', () => {
  for (const code of ['HPE_HEADER_OVERFLOW', 'HPE_INVALID_HEADER_TOKEN', 'HPE_INVALID_CONTENT_LENGTH',
    'HPE_INVALID_TRANSFER_ENCODING', 'HPE_INVALID_CHUNK_SIZE', 'HPE_INVALID_STATUS']) {
    assert.equal(knownErrorDetail({ code, message: 'secret response headers' }), 'http_protocol_error');
  }
  for (const code of ['Z_DATA_ERROR', 'Z_BUF_ERROR', 'Z_MEM_ERROR', 'Z_NEED_DICT', 'ERR_ZLIB_INITIALIZATION_FAILED']) {
    assert.equal(knownErrorDetail({ code, message: 'secret compressed response' }), 'response_decompression_error');
  }
  assert.equal(knownErrorDetail({ code: 'Z_DATA_ERROR', message: 'too many redirects' }), 'redirect_limit');
});

test('unknown secret text and codes, including family lookalikes, produce no detail', () => {
  for (const error of [
    new Error('secret account cookie'), { code: 'secret', message: 'secret' },
    { code: 'HPE_SECRET_COOKIE' }, { code: 'Z_SECRET_BODY' },
    { code: 'HPE_HEADER_OVERFLOW\nsecret' }, { code: 'Z_DATA_ERROR:secret' },
    { code: 'hpe_invalid_status' }, { code: 'ECONNRESET' },
    null, undefined, 'too many redirects', 999,
  ]) assert.equal(knownErrorDetail(error), undefined);
  assert.equal(knownErrorDetail({ get message() { throw new Error('secret getter'); } }), undefined);
});

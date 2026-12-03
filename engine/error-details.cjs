'use strict';

// Fetchary includes request URLs in wrapper messages. Only exact, fixed messages
// from its pinned implementation may become a public diagnostic detail.
const MESSAGE_DETAILS = new Map([
  ['too many redirects', 'redirect_limit'],
  ['response exceeds maxResponseBytes', 'response_size_limit'],
  ['fetch returned an invalid response', 'invalid_response'],
  ['request timed out', 'request_timeout'],
  ['DNS lookup timed out', 'dns_timeout'],
  ['browser capture timed out', 'browser_timeout'],
]);

// Classify a fixed set of Node HTTP parser and decompressor codes. Neither raw
// codes nor arbitrary strings sharing a prefix leave this module.
const HTTP_PROTOCOL_CODES = new Set([
  'HPE_HEADER_OVERFLOW', 'HPE_INVALID_CONSTANT', 'HPE_INVALID_VERSION',
  'HPE_INVALID_STATUS', 'HPE_INVALID_HEADER_TOKEN', 'HPE_INVALID_CONTENT_LENGTH',
  'HPE_UNEXPECTED_CONTENT_LENGTH', 'HPE_INVALID_CHUNK_SIZE', 'HPE_INVALID_EOF_STATE',
  'HPE_INVALID_TRANSFER_ENCODING', 'HPE_LF_EXPECTED', 'HPE_UNEXPECTED_SPACE',
]);
const DECOMPRESSION_CODES = new Set([
  'Z_DATA_ERROR', 'Z_BUF_ERROR', 'Z_MEM_ERROR', 'Z_NEED_DICT',
  'ERR_ZLIB_INITIALIZATION_FAILED',
]);

function knownErrorDetail(error) {
  if (!error || typeof error !== 'object') return undefined;
  try {
    const messageDetail = MESSAGE_DETAILS.get(error.message);
    if (messageDetail) return messageDetail;
    if (HTTP_PROTOCOL_CODES.has(error.code)) return 'http_protocol_error';
    if (DECOMPRESSION_CODES.has(error.code)) return 'response_decompression_error';
  } catch {
    // Error-like objects may have getters that throw. Diagnostics must still
    // avoid copying their values or replacing the original failure.
  }
  return undefined;
}

module.exports = { knownErrorDetail };

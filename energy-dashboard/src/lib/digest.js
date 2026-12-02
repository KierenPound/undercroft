/**
 * HTTP Digest auth (RFC 2617) — used by myenergi.
 *
 * Digest needs an MD5 implementation, which Web Crypto lacks; see ./md5.js.
 * @module lib/digest
 */
import { md5Hex } from './md5.js';

/**
 * Parse a `WWW-Authenticate: Digest ...` challenge into its parameters.
 * @param {string} header
 * @returns {Record<string, string>}
 */
export function parseChallenge(header) {
  const params = {};
  const re = /(\w+)\s*=\s*(?:"([^"]*)"|([^,]*))/g;
  let match;
  while ((match = re.exec(header)) !== null) {
    params[match[1]] = match[2] !== undefined ? match[2] : match[3].trim();
  }
  return params;
}

/**
 * Build an `Authorization: Digest ...` header value.
 * @param {Object} args
 * @param {string} args.username
 * @param {string} args.password
 * @param {string} args.method
 * @param {string} args.uri
 * @param {Record<string,string>} args.challenge
 * @param {string} [args.cnonce]
 * @param {string} [args.nc]
 * @returns {string}
 */
export function digestAuthHeader({ username, password, method, uri, challenge, cnonce = '0a4f113b', nc = '00000001' }) {
  const algorithm = (challenge.algorithm || 'MD5').toUpperCase();
  if (algorithm !== 'MD5') {
    throw new Error(`Unsupported digest algorithm "${challenge.algorithm}".`);
  }
  const qop = challenge.qop ? challenge.qop.split(',')[0].trim() : null;

  const ha1 = md5Hex(`${username}:${challenge.realm}:${password}`);
  const ha2 = md5Hex(`${method}:${uri}`);
  const response = qop
    ? md5Hex(`${ha1}:${challenge.nonce}:${nc}:${cnonce}:${qop}:${ha2}`)
    : md5Hex(`${ha1}:${challenge.nonce}:${ha2}`);

  let header = `Digest username="${username}", realm="${challenge.realm}", ` +
    `nonce="${challenge.nonce}", uri="${uri}"`;
  if (qop) header += `, qop=${qop}, nc=${nc}, cnonce="${cnonce}"`;
  if (challenge.opaque) header += `, opaque="${challenge.opaque}"`;
  header += `, response="${response}"`;
  return header;
}

/**
 * GET a URL using a two-step digest handshake: probe without auth, then retry
 * with the challenge answered.
 * @param {string} url
 * @param {{username: string, password: string}} creds
 * @returns {Promise<any>} Parsed JSON body.
 */
export async function digestGetJson(url, { username, password }) {
  const first = await fetch(url);
  if (first.ok) return first.json();
  if (first.status !== 401) {
    throw new Error(`Digest ${url} → HTTP ${first.status}.`);
  }

  const challengeHeader = first.headers.get('www-authenticate') || '';
  const challenge = parseChallenge(challengeHeader);
  if (!challenge.realm || !challenge.nonce) {
    throw new Error('Digest: server did not send a usable challenge.');
  }

  const uri = new URL(url).pathname + new URL(url).search;
  const authorization = digestAuthHeader({ username, password, method: 'GET', uri, challenge });

  const second = await fetch(url, { headers: { Authorization: authorization } });
  if (!second.ok) throw new Error(`Digest (authenticated) ${url} → HTTP ${second.status}.`);
  return second.json();
}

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
 * Probe a URL to obtain the server's digest challenge.
 * Returns null if the endpoint does not require authentication.
 * @param {string} url
 * @returns {Promise<Record<string,string> | null>}
 */
export async function fetchDigestChallenge(url) {
  const res = await fetch(url);
  if (res.ok) return null;
  if (res.status !== 401) {
    throw new Error(`Digest ${url} → HTTP ${res.status}.`);
  }
  const challenge = parseChallenge(res.headers.get('www-authenticate') || '');
  if (!challenge.realm || !challenge.nonce) {
    throw new Error('Digest: server did not send a usable challenge.');
  }
  return challenge;
}

/**
 * GET a URL using a pre-obtained digest challenge, with a caller-supplied
 * nonce count. The nonce may be reused across requests to the same server
 * as long as it remains valid; the `nc` counter must increment per request.
 * @param {string} url
 * @param {{username: string, password: string}} creds
 * @param {Record<string,string>} challenge
 * @param {number} nc
 * @returns {Promise<any>} Parsed JSON body.
 */
export async function digestGetJsonWithChallenge(url, { username, password }, challenge, nc) {
  const uri = new URL(url).pathname + new URL(url).search;
  const authorization = digestAuthHeader({
    username, password, method: 'GET', uri, challenge,
    nc: String(nc).padStart(8, '0')
  });
  const res = await fetch(url, { headers: { Authorization: authorization } });
  if (res.status === 401) {
    throw new Error(`Digest (nonce stale) ${url} → HTTP 401.`);
  }
  if (!res.ok) {
    const challengeInfo = `realm=${challenge.realm}, qop=${challenge.qop || 'none'}`;
    throw new Error(`Digest (authenticated) ${url} → HTTP ${res.status}. Challenge: ${challengeInfo}`);
  }
  return res.json();
}

/**
 * GET a URL using a two-step digest handshake: probe without auth, then retry
 * with the challenge answered.
 * @param {string} url
 * @param {{username: string, password: string}} creds
 * @returns {Promise<any>} Parsed JSON body.
 */
export async function digestGetJson(url, { username, password }) {
  const challenge = await fetchDigestChallenge(url);
  if (challenge === null) {
    const res = await fetch(url);
    return res.json();
  }
  return digestGetJsonWithChallenge(url, { username, password }, challenge, 1);
}

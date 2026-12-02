/**
 * Project token generation.
 * @module lib/token
 */
import { toBase64Url } from './encoding.js';

/**
 * Generate a URL-safe random project token (32 chars at the default 24 bytes).
 * @param {number} [byteLength] Entropy in bytes; must be >= 16 (128 bits).
 * @returns {string}
 */
export function newToken(byteLength = 24) {
  if (byteLength < 16) throw new Error('Token entropy must be at least 128 bits.');
  return toBase64Url(crypto.getRandomValues(new Uint8Array(byteLength)));
}

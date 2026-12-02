/**
 * AES-GCM helpers for encrypting provider credentials at rest.
 *
 * The passphrase lives only in the Worker secret `CREDS_KEY` and is never
 * stored in Supabase, so a database leak alone exposes no provider passwords.
 * The 256-bit key is a SHA-256 of the passphrase.
 *
 * @module lib/crypto
 */
import { toBase64, fromBase64 } from './encoding.js';

const encoder = new TextEncoder();
const decoder = new TextDecoder();

/**
 * @typedef {Object} EncryptedBlob
 * @property {number} v    Format version.
 * @property {string} iv   Base64 96-bit nonce.
 * @property {string} ct   Base64 ciphertext.
 */

/**
 * Derive a 256-bit AES-GCM key from the passphrase.
 * @param {string} passphrase
 * @returns {Promise<CryptoKey>}
 */
async function keyFrom(passphrase) {
  if (!passphrase) throw new Error('Missing CREDS_KEY.');
  const digest = await crypto.subtle.digest('SHA-256', encoder.encode(passphrase));
  return crypto.subtle.importKey('raw', digest, { name: 'AES-GCM' }, false, ['encrypt', 'decrypt']);
}

/**
 * Encrypt a JSON-serialisable value.
 * @param {string} passphrase
 * @param {unknown} value
 * @returns {Promise<EncryptedBlob>}
 */
export async function encryptJson(passphrase, value) {
  const key = await keyFrom(passphrase);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const ciphertext = await crypto.subtle.encrypt(
    { name: 'AES-GCM', iv },
    key,
    encoder.encode(JSON.stringify(value))
  );
  return { v: 1, iv: toBase64(iv), ct: toBase64(new Uint8Array(ciphertext)) };
}

/**
 * Decrypt a blob produced by {@link encryptJson}.
 * @param {string} passphrase
 * @param {EncryptedBlob} blob
 * @returns {Promise<any>}
 */
export async function decryptJson(passphrase, blob) {
  if (!blob || typeof blob.iv !== 'string' || typeof blob.ct !== 'string') {
    throw new Error('Malformed encrypted blob.');
  }
  const key = await keyFrom(passphrase);
  const plaintext = await crypto.subtle.decrypt(
    { name: 'AES-GCM', iv: fromBase64(blob.iv) },
    key,
    fromBase64(blob.ct)
  );
  return JSON.parse(decoder.decode(plaintext));
}

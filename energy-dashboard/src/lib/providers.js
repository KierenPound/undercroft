/**
 * Shared encryption of the `providers` object.
 * @module lib/providers
 */
import { decryptJson, encryptJson } from './crypto.js';

/** The services a project can configure. */
export const KINDS = ['energy', 'battery', 'ev'];

/**
 * Merge incoming provider settings into the stored ones, encrypting any
 * credentials so plaintext never reaches the database.
 * @param {string} credsKey  Worker secret `CREDS_KEY`.
 * @param {any} incoming     `{ energy?: {adapter?, creds?}, ... }`
 * @param {any} existing     The project's current `providers` object.
 * @returns {Promise<object>}
 */
export async function encodeProviders(credsKey, incoming, existing = {}) {
  const merged = { ...existing };
  for (const kind of KINDS) {
    const entry = incoming?.[kind];
    if (!entry) continue;
    const next = { ...(merged[kind] ?? {}) };
    if (entry.adapter) next.adapter = String(entry.adapter);
    if (entry.creds) {
      const previous = next.creds ? await decryptJson(credsKey, next.creds) : {};
      next.creds = await encryptJson(credsKey, { ...previous, ...entry.creds });
    }
    merged[kind] = next;
  }
  return merged;
}

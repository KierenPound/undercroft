/**
 * Shared encryption of the `providers` object.
 * @module lib/providers
 */
import { decryptJson, encryptJson } from './crypto.js';

/** The services a project can configure. */
export const KINDS = ['energy', 'battery', 'ev'];

/** Known non-secret config keys per provider kind. These live in plaintext
 *  `config`; anything else in a provider entry is treated as a secret and
 *  stored encrypted in `creds`. */
export const CONFIG_KEYS = {
  energy: ['accountNumber', 'mpan', 'serial', 'tariffCode', 'gasMprn', 'gasSerial', 'gasTariffCode', 'gasUnit'],
  battery: ['account', 'sn'],
  ev: ['hub', 'serial']
};

/**
 * Merge incoming provider settings into the stored ones, encrypting any
 * credentials so plaintext never reaches the database.
 *
 * Incoming entries may contain:
 *   - `adapter`  — provider id (plaintext)
 *   - `config`   — non-secret display values (plaintext, returned to the page)
 *   - `creds`    — secret values (encrypted)
 *
 * @param {string} credsKey  Worker secret `CREDS_KEY`.
 * @param {any} incoming     `{ energy?: {adapter?, config?, creds?}, ... }`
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
    if (entry.config && typeof entry.config === 'object') {
      next.config = { ...(next.config ?? {}), ...entry.config };
    }
    if (entry.creds) {
      const previous = next.creds ? await decryptJson(credsKey, next.creds) : {};
      const mergedCreds = { ...previous, ...entry.creds };
      // Migration: pull known non-secret keys out of the encrypted blob into
      // plaintext `config`, then strip them from `creds`. This fixes stale
      // values (e.g. a hub serial accidentally stored as the Zappi serial)
      // lingering in the encrypted blob from before the config/creds split.
      const configKeys = CONFIG_KEYS[kind] || [];
      if (configKeys.length) {
        const cfg = next.config ?? {};
        let configChanged = false;
        for (const key of configKeys) {
          if (mergedCreds[key] !== undefined && cfg[key] === undefined) {
            cfg[key] = mergedCreds[key];
            configChanged = true;
          }
          delete mergedCreds[key];
        }
        if (configChanged) next.config = cfg;
      }
      next.creds = await encryptJson(credsKey, mergedCreds);
    }
    merged[kind] = next;
  }
  return merged;
}

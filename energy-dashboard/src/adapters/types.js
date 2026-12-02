/**
 * Provider adapter contract.
 *
 * Every provider — an energy supplier, a battery, an EV charger — implements
 * one of these shapes. Adding or swapping a provider is a new file plus a
 * registry entry; the dashboard page never changes.
 *
 * @module adapters/types
 */

/**
 * @typedef {Object} AdapterOptions
 * @property {string} fromIso  Period start (ISO 8601).
 * @property {string} toIso    Period end (ISO 8601).
 */

/**
 * @typedef {Object} ProviderAdapter
 * @property {string} id    Unique provider id, e.g. "octopus".
 * @property {'energy'|'battery'|'ev'} kind
 * @property {(creds: object, opts: AdapterOptions) => Promise<object>} fetch
 */

/**
 * Validate an adapter at registration time so a typo fails loudly.
 * @param {ProviderAdapter} adapter
 * @returns {ProviderAdapter}
 */
export function assertAdapter(adapter) {
  if (
    !adapter ||
    typeof adapter.id !== 'string' ||
    typeof adapter.kind !== 'string' ||
    typeof adapter.fetch !== 'function'
  ) {
    throw new Error('Invalid provider adapter: expected { id, kind, fetch }.');
  }
  return adapter;
}

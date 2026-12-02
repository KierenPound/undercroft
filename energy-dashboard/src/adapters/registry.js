/**
 * Provider registry — the single place a provider is registered.
 *
 * Adding a provider (e.g. a new energy supplier) means one adapter file and
 * one line here; the dashboard page is untouched.
 *
 * @module adapters/registry
 */
import { assertAdapter } from './types.js';
import { octopusAdapter } from './octopus.js';
import { hanchuAdapter } from './hanchu.js';
import { myenergiAdapter } from './myenergi.js';

/** @type {Record<string, import('./types.js').ProviderAdapter>} */
const ADAPTERS = {
  octopus: octopusAdapter,
  hanchu: hanchuAdapter,
  myenergi: myenergiAdapter
};

/**
 * @param {string} id
 * @returns {import('./types.js').ProviderAdapter}
 */
export function getAdapter(id) {
  const adapter = ADAPTERS[id];
  if (!adapter) throw new Error(`Unknown provider "${id}".`);
  return assertAdapter(adapter);
}

/**
 * @returns {string[]}
 */
export function adapterIds() {
  return Object.keys(ADAPTERS);
}

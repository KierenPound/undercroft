/**
 * Hanchu iESS3 battery adapter.
 *
 * A direct port of the local `hanchu_proxy.py` client, so the proxy can be
 * retired once the dashboard runs through the Worker. Tokens are valid for
 * roughly a month, but the Worker is stateless, so a login is performed per
 * request; short-lived edge caching is a later optimisation.
 *
 * @module adapters/hanchu
 */
import { ApiError } from '../lib/http.js';

const DEFAULT_BASE = 'https://iess3.hanchuess.com';

/**
 * Normalise a power reading to watts (getDeviceStatus mixes W and kW).
 * @param {unknown} value
 * @param {unknown} unit
 * @returns {number|null}
 */
function toWatts(value, unit) {
  const v = Number(value);
  if (!Number.isFinite(v)) return null;
  const u = unit ? String(unit).trim().toLowerCase() : '';
  if (u === 'kw') return Math.round(v * 1000 * 10) / 10;
  if (u === 'w') return Math.round(v * 10) / 10;
  return Math.abs(v) < 10 ? Math.round(v * 1000 * 10) / 10 : Math.round(v * 10) / 10;
}

/**
 * @param {unknown} value
 * @returns {number|null}
 */
function toKwh(value) {
  const v = Number(value);
  return Number.isFinite(v) ? Math.round(v * 1000) / 1000 : null;
}

/**
 * @param {unknown} rawSoc
 * @returns {number|null} State of charge as a percentage.
 */
function toSoc(rawSoc) {
  const v = Number(rawSoc);
  if (!Number.isFinite(v)) return null;
  return v <= 1.5 ? Math.round(v * 100 * 10) / 10 : Math.round(v * 10) / 10;
}

/**
 * POST JSON to the Hanchu cloud, returning `{ code: 401 }` on auth failure.
 * @param {string} base
 * @param {string} path
 * @param {object} body
 * @param {string} [token]
 * @returns {Promise<any>}
 */
async function postJson(base, path, body, token) {
  const headers = { 'Content-Type': 'application/json', appPlat: 'ha', locale: 'en' };
  if (token) headers['access-token'] = token;
  const res = await fetch(base + path, { method: 'POST', headers, body: JSON.stringify(body) });
  if (res.status === 401) return { code: 401 };
  if (!res.ok) throw new ApiError(502, `Hanchu ${path} → HTTP ${res.status}.`);
  return res.json();
}

/**
 * @param {string} base
 * @param {string} account
 * @param {string} password
 * @returns {Promise<string>} Access token.
 */
async function login(base, account, password) {
  const result = await postJson(base, '/gateway/identify/auth/token', { account, pwd: password });
  const token = result?.data;
  if (!result?.success || !token) {
    throw new ApiError(401, `Hanchu login failed: ${result?.msg || result?.code || 'unknown error'}.`);
  }
  return token;
}

/** @type {import('./types.js').ProviderAdapter} */
export const hanchuAdapter = {
  id: 'hanchu',
  kind: 'battery',

  /**
   * @param {{account?: string, password?: string, sn?: string, baseUrl?: string}} creds
   */
  async fetch(creds) {
    const { account, password, sn } = creds ?? {};
    const base = (creds?.baseUrl || DEFAULT_BASE).replace(/\/+$/, '');
    if (!account || !password) throw new ApiError(400, 'Hanchu: account and password are required.');
    if (!sn) throw new ApiError(400, 'Hanchu: sn is required.');

    let token = await login(base, account, password);
    let status = await postJson(base, '/gateway/app/ha/getDeviceStatus', { sn }, token);
    if (status?.code === 401) {
      token = await login(base, account, password);
      status = await postJson(base, '/gateway/app/ha/getDeviceStatus', { sn }, token);
    }
    if (!status?.success) {
      throw new ApiError(502, `Hanchu getDeviceStatus failed: ${status?.msg || status?.code || 'unknown error'}.`);
    }
    const data = status.data ?? {};

    // Today's counters live on a separate endpoint; an idle battery still has a SOC.
    let stats = {};
    try {
      const statsRes = await postJson(base, '/gateway/app/ha/getDeviceStatistics', { sn }, token);
      if (statsRes?.success) stats = statsRes.data ?? {};
    } catch {
      stats = {};
    }

    return {
      source: 'hanchu',
      sn,
      soc: toSoc(data.batSoc),
      batteryPowerW: toWatts(data.batP, data.batPUnit),
      pvPowerW: toWatts(data.pvTtPwr, data.pvTtPwrUnit),
      gridPowerW: toWatts(data.meterPPwr, data.meterPPwrUnit),
      loadPowerW: toWatts(data.loadPwr, data.loadPwrUnit),
      chargeTodayKwh: toKwh(stats.batCharge),
      dischargeTodayKwh: toKwh(stats.batDisCharge),
      updated: new Date().toISOString()
    };
  }
};

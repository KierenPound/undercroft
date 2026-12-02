/**
 * Octopus Energy adapter (energy supplier).
 *
 * Mirrors the calls the dashboard page already makes so the data shape stays
 * familiar: half-hourly consumption intervals plus tariff unit rates.
 *
 * @module adapters/octopus
 */
import { ApiError } from '../lib/http.js';

const BASE = 'https://api.oegb-kraken.energy/v1';

/** Octopus uses HTTP Basic with the API key as the username and no password. */
const basic = (apiKey) => 'Basic ' + btoa(apiKey + ':');

/**
 * @param {string} url
 * @param {string} apiKey
 * @returns {Promise<any>}
 */
async function getJson(url, apiKey) {
  const res = await fetch(url, { headers: { Authorization: basic(apiKey) } });
  if (!res.ok) {
    const hint =
      res.status === 401 ? 'check the API key' :
      res.status === 403 ? 'this key has no access to that MPAN' :
      res.status === 404 ? 'check the MPAN, meter serial and tariff' :
      'unexpected response';
    throw new ApiError(res.status >= 400 && res.status < 500 ? res.status : 502,
      `Octopus request failed (HTTP ${res.status}) — ${hint}.`);
  }
  return res.json();
}

/**
 * Derive the product code from a tariff code.
 *
 * Tariff codes look like "E-1R-GO-22-11-01-A"; the product code is everything
 * between the rate indicator (1R/2R) and the region letter.
 * @param {string} tariffCode
 * @returns {string}
 */
export function productCodeFromTariff(tariffCode) {
  if (!tariffCode) return '';
  const parts = tariffCode.trim().split('-');
  if (parts.length < 4) return '';
  return parts.slice(2, -1).join('-');
}

/**
 * Fetch every half-hourly consumption interval, following pagination.
 * @param {{apiKey: string, mpan: string, serial: string, fromIso: string, toIso: string}} args
 * @returns {Promise<{start: string, end: string, kwh: number}[]>}
 */
export async function fetchConsumption({ apiKey, mpan, serial, fromIso, toIso }) {
  const params = new URLSearchParams({
    period_from: fromIso,
    period_to: toIso,
    order_by: 'period',
    page_size: '1500'
  });
  let url = `${BASE}/electricity-meter-points/${encodeURIComponent(mpan)}` +
    `/meters/${encodeURIComponent(serial)}/consumption/?${params}`;

  const intervals = [];
  let pages = 0;
  while (url) {
    if (++pages > 200) throw new ApiError(502, 'Octopus: pagination guard tripped.');
    const payload = await getJson(url, apiKey);
    for (const row of payload.results ?? []) {
      intervals.push({
        start: row.interval_start,
        end: row.interval_end,
        kwh: Number(row.consumption) || 0
      });
    }
    url = payload.next || null;
  }
  return intervals;
}

/**
 * Fetch standard (day/peak) and off-peak unit rates for a tariff.
 *
 * Dual-rate tariffs (Go, Intelligent Go, Economy 7) expose the peak rate as
 * "day-unit-rates" and the off-peak rate as "night-unit-rates"; single-rate
 * tariffs use "standard-unit-rates". Try day first, fall back to standard, and
 * tolerate a missing endpoint (404) for any of them.
 * @param {{apiKey: string, productCode: string, tariffCode: string, fromIso: string, toIso: string}} args
 * @returns {Promise<{standard: object[], night: object[]}>}
 */
export async function fetchRates({ apiKey, productCode, tariffCode, fromIso, toIso }) {
  const base = `${BASE}/products/${encodeURIComponent(productCode)}` +
    `/electricity-tariffs/${encodeURIComponent(tariffCode)}`;
  const params = new URLSearchParams({ period_from: fromIso, period_to: toIso, page_size: '1500' });

  let standard = await fetchRatePageOptional(`${base}/day-unit-rates/?${params}`, apiKey);
  if (!standard || !standard.length) {
    standard = (await fetchRatePageOptional(`${base}/standard-unit-rates/?${params}`, apiKey)) || [];
  }
  const night = (await fetchRatePageOptional(`${base}/night-unit-rates/?${params}`, apiKey)) || [];
  return { standard, night };
}

/**
 * @param {string} url
 * @param {string} apiKey
 * @returns {Promise<object[] | null>} Rates, or null when the endpoint is absent (404).
 */
async function fetchRatePageOptional(url, apiKey) {
  try {
    return await fetchRatePage(url, apiKey);
  } catch (err) {
    if (err.status === 404) return null;
    throw err;
  }
}

/**
 * @param {string} url
 * @param {string} apiKey
 * @returns {Promise<object[]>}
 */
async function fetchRatePage(url, apiKey) {
  const payload = await getJson(url, apiKey);
  return (payload.results ?? []).map((r) => ({
    valid_from: r.valid_from,
    valid_to: r.valid_to,
    value_inc_vat: r.value_inc_vat
  }));
}

/** @type {import('./types.js').ProviderAdapter} */
export const octopusAdapter = {
  id: 'octopus',
  kind: 'energy',

  /**
   * @param {{apiKey?: string, mpan?: string, serial?: string, tariffCode?: string, productCode?: string}} creds
   * @param {import('./types.js').AdapterOptions} opts
   */
  async fetch(creds, opts) {
    const { apiKey, mpan, serial, tariffCode, productCode } = creds ?? {};
    if (!apiKey) throw new ApiError(400, 'Octopus: apiKey is required.');
    if (!mpan || !serial) throw new ApiError(400, 'Octopus: mpan and serial are required.');

    const intervals = await fetchConsumption({
      apiKey, mpan, serial, fromIso: opts.fromIso, toIso: opts.toIso
    });

    const resolvedProduct = productCode || productCodeFromTariff(tariffCode);
    const rates = tariffCode && resolvedProduct
      ? await fetchRates({
          apiKey, productCode: resolvedProduct, tariffCode,
          fromIso: opts.fromIso, toIso: opts.toIso
        })
      : { standard: [], night: [] };

    return {
      source: 'octopus',
      meter: {
        mpan, serial,
        tariffCode: tariffCode || null,
        productCode: resolvedProduct || null
      },
      intervals,
      rates
    };
  }
};

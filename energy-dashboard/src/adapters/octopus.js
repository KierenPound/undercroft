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

  return fetchConsumptionPages(url, apiKey);
}

/**
 * Fetch gas usage and normalise it to kWh. SMETS2 returns cubic metres; SMETS1
 * Secure meters may already report kWh, so the configured source unit matters.
 * @param {{apiKey: string, mprn: string, serial: string, fromIso: string, toIso: string, unit?: 'm3'|'kwh'}} args
 */
export async function fetchGasConsumption({ apiKey, mprn, serial, fromIso, toIso, unit = 'm3' }) {
  const params = new URLSearchParams({
    period_from: fromIso,
    period_to: toIso,
    order_by: 'period',
    page_size: '1500'
  });
  const url = `${BASE}/gas-meter-points/${encodeURIComponent(mprn)}` +
    `/meters/${encodeURIComponent(serial)}/consumption/?${params}`;
  const factor = unit === 'm3' ? (1.02264 * 39.4 / 3.6) : 1;
  const rows = await fetchConsumptionPages(url, apiKey);
  return rows.map((row) => ({
    ...row,
    rawConsumption: row.kwh,
    kwh: Math.round(row.kwh * factor * 1000) / 1000
  }));
}

/**
 * Fetch every consumption interval, following pagination.
 * @param {string} initialUrl
 * @param {string} apiKey
 */
async function fetchConsumptionPages(initialUrl, apiKey) {
  const intervals = [];
  let pages = 0;
  let url = initialUrl;
  while (url) {
    if (++pages > 200) throw new ApiError(502, 'Octopus: consumption pagination guard tripped.');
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
 * Fetch gas unit rates and standing charges for a tariff.
 * @param {{apiKey: string, productCode: string, tariffCode: string, fromIso: string, toIso: string}} args
 */
export async function fetchGasRates({ apiKey, productCode, tariffCode, fromIso, toIso }) {
  const base = `${BASE}/products/${encodeURIComponent(productCode)}` +
    `/gas-tariffs/${encodeURIComponent(tariffCode)}`;
  const params = new URLSearchParams({ period_from: fromIso, period_to: toIso, page_size: '1500' });
  const unit = (await fetchRatePageOptional(`${base}/standard-unit-rates/?${params}`, apiKey)) || [];
  const standing = (await fetchRatePageOptional(`${base}/standing-charges/?${params}`, apiKey)) || [];
  return { unit, standing };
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
    const { apiKey, mpan, serial, tariffCode, productCode, gasMprn, gasSerial, gasTariffCode, gasUnit } = creds ?? {};
    if (!apiKey) throw new ApiError(400, 'Octopus: apiKey is required.');

    const resolvedProduct = productCode || productCodeFromTariff(tariffCode);
    let intervals = [];
    let rates = { standard: [], night: [] };
    let energyError = null;
    let ratesError = null;
    if (!mpan || !serial) {
      energyError = 'Octopus: electricity MPAN and meter serial are required.';
    } else {
      try {
        intervals = await fetchConsumption({
          apiKey, mpan, serial, fromIso: opts.fromIso, toIso: opts.toIso
        });
      } catch (error) {
        energyError = error.message;
      }
      if (tariffCode && resolvedProduct) {
        try {
          rates = await fetchRates({
            apiKey, productCode: resolvedProduct, tariffCode,
            fromIso: opts.fromIso, toIso: opts.toIso
          });
        } catch (error) {
          ratesError = error.message;
        }
      }
    }

    let gas = null;
    if (gasMprn || gasSerial) {
      if (!gasMprn || !gasSerial) {
        gas = { error: 'Octopus gas: both MPRN and gas meter serial are required.' };
      } else {
        try {
          const gasIntervals = await fetchGasConsumption({
            apiKey, mprn: gasMprn, serial: gasSerial,
            fromIso: opts.fromIso, toIso: opts.toIso, unit: gasUnit === 'kwh' ? 'kwh' : 'm3'
          });
          const gasProductCode = productCodeFromTariff(gasTariffCode);
          let gasRates = { unit: [], standing: [] };
          let gasRatesError = null;
          if (gasTariffCode && gasProductCode) {
            try {
              gasRates = await fetchGasRates({
                apiKey, productCode: gasProductCode, tariffCode: gasTariffCode,
                fromIso: opts.fromIso, toIso: opts.toIso
              });
            } catch (error) {
              gasRatesError = error.message;
            }
          }
          gas = {
            source: 'octopus',
            meter: { mprn: gasMprn, serial: gasSerial, tariffCode: gasTariffCode || null },
            unit: gasUnit === 'kwh' ? 'kwh' : 'm3',
            intervals: gasIntervals,
            rates: gasRates,
            ...(gasRatesError ? { ratesError: gasRatesError } : {})
          };
        } catch (error) {
          gas = { source: 'octopus', error: error.message };
        }
      }
    }

    return {
      source: 'octopus',
      meter: {
        mpan: mpan || null, serial: serial || null,
        tariffCode: tariffCode || null,
        productCode: resolvedProduct || null
      },
      intervals,
      rates,
      ...(energyError ? { error: energyError } : {}),
      ...(ratesError ? { ratesError } : {}),
      gas
    };
  }
};

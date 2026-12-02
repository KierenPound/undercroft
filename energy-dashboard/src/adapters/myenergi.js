/**
 * myenergi (Zappi) EV adapter.
 *
 * myenergi uses HTTP Digest auth (username = hub serial, password = API key)
 * directly against `api.myenergi.net`, so no local proxy is required once the
 * Worker makes the call. Digest is implemented in ../lib/digest.js.
 *
 * @module adapters/myenergi
 */
import { ApiError } from '../lib/http.js';
import { digestGetJson } from '../lib/digest.js';

const DIRECTOR = 'https://director.myenergi.net/cgi-jstatus-*';
const HOST = 'https://s18.myenergi.net';

/**
 * Ask the director which shard serves this hub.
 * @param {{username: string, password: string}} creds
 * @returns {Promise<string>} Base URL, e.g. https://s18.myenergi.net
 */
async function resolveServer({ username, password }) {
  try {
    const res = await fetch(DIRECTOR);
    const shard = res.headers.get('x-myenergi-asn');
    return shard ? `https://${shard}` : HOST;
  } catch {
    return HOST;
  }
}

/**
 * @param {string} serial
 * @param {Date} day
 * @returns {string} myenergi day endpoint for that shard-relative path.
 */
function dayPath(serial, day) {
  const dd = String(day.getUTCDate()).padStart(2, '0');
  const mm = String(day.getUTCMonth() + 1).padStart(2, '0');
  const yyyy = day.getUTCFullYear();
  return `/cgi-jday-Z${serial}-${yyyy}-${mm}-${dd}`;
}

/**
 * @param {string} fromIso
 * @param {string} toIso
 * @returns {Date[]} One entry per UTC day in the range (capped at 60).
 */
function daysBetween(fromIso, toIso) {
  const days = [];
  const start = new Date(fromIso);
  const end = new Date(toIso);
  for (let d = new Date(Date.UTC(start.getUTCFullYear(), start.getUTCMonth(), start.getUTCDate()));
       d <= end; d.setUTCDate(d.getUTCDate() + 1)) {
    days.push(new Date(d));
    if (days.length > 60) break;
  }
  return days;
}

/** @type {import('./types.js').ProviderAdapter} */
export const myenergiAdapter = {
  id: 'myenergi',
  kind: 'ev',

  /**
   * @param {{hub?: string, serial?: string, apiKey?: string}} creds
   * @param {import('./types.js').AdapterOptions} opts
   */
  async fetch(creds, opts) {
    const hub = creds?.hub;
    const serial = creds?.serial || hub;
    const apiKey = creds?.apiKey;
    if (!hub || !apiKey) throw new ApiError(400, 'myenergi: hub and apiKey are required.');

    const username = String(hub);
    const server = await resolveServer({ username, password: apiKey });

    const intervals = [];
    for (const day of daysBetween(opts.fromIso, opts.toIso)) {
      const url = server + dayPath(serial, day);
      let payload;
      try {
        payload = await digestGetJson(url, { username, password: apiKey });
      } catch (err) {
        throw new ApiError(502, `myenergi: ${err.message}`);
      }
      const rows = payload?.[`Z${serial}`] ?? [];
      for (const row of rows) {
        const start = new Date(Date.UTC(row.yr, row.mon - 1, row.dom, row.hr ?? 0, row.min ?? 0));
        intervals.push({ start: start.toISOString(), kwh: Number(row.imp) || 0 });
      }
    }

    return { source: 'myenergi', serial: String(serial), intervals };
  }
};

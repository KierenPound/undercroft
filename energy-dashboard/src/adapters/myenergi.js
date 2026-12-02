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
import { digestGetJsonWithChallenge, fetchDigestChallenge } from '../lib/digest.js';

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
 * The myenergi day endpoint returns rows keyed by "<deviceClass><serial>",
 * where the device-class prefix may differ from the "Z" used in the request
 * URL (e.g. "U" for some Zappi models). Find the matching key dynamically.
 * @param {Record<string, any>} payload
 * @param {string} serial
 * @returns {any[]}
 */
function findRows(payload, serial) {
  if (!payload || typeof payload !== 'object') return [];
  const suffix = String(serial);
  for (const [key, value] of Object.entries(payload)) {
    if (key.length > suffix.length && key.endsWith(suffix) && /^[A-Za-z]/.test(key)) {
      return Array.isArray(value) ? value : [];
    }
  }
  return [];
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
    const apiKey = creds?.apiKey;
    if (!hub || !apiKey) throw new ApiError(400, 'myenergi: hub and apiKey are required.');

    const username = String(hub);
    const server = await resolveServer({ username, password: apiKey });

    // Obtain the digest challenge once and reuse the server nonce across every
    // subsequent request, incrementing the nonce count. This halves the number
    // of subrequests (otherwise each digest call does a 401 + retry).
    const challenge = await fetchDigestChallenge(server + '/cgi-jstatus-Z');
    let nc = 1;

    /**
     * Fetch a JSON URL using the shared challenge. If the server rejects with
     * 401 (nonce expired), refresh the challenge and retry once.
     * @param {string} url
     * @returns {Promise<any>}
     */
    const authenticatedGet = async (url) => {
      try {
        return await digestGetJsonWithChallenge(url, { username, password: apiKey }, challenge, nc++);
      } catch (err) {
        if (!String(err.message).includes('nonce stale')) throw err;
        const fresh = await fetchDigestChallenge(url);
        if (fresh) Object.assign(challenge, fresh);
        nc = 1;
        return digestGetJsonWithChallenge(url, { username, password: apiKey }, challenge, nc++);
      }
    };

    // Discover the Zappi serial if not provided — the day endpoint needs the
    // device serial, not the hub serial. If a stored serial equals the hub
    // serial, it is a stale value from before the config/creds split and we
    // re-discover the real device serial instead.
    let serial = creds?.serial;
    if (!serial || serial === String(hub)) {
      serial = undefined;
      try {
        const statusUrl = server + '/cgi-jstatus-Z';
        const status = await authenticatedGet(statusUrl);
        const zappi = status?.['zappi']?.[0];
        if (zappi?.sno) serial = String(zappi.sno);
      } catch (err) {
        throw new ApiError(502, `myenergi: failed to discover Zappi serial — ${err.message}`);
      }
    }
    if (!serial) {
      throw new ApiError(404, 'myenergi: no Zappi device found for this hub. Enter the Zappi serial manually.');
    }

    const intervals = [];
    for (const day of daysBetween(opts.fromIso, opts.toIso)) {
      const url = server + dayPath(serial, day);
      let payload;
      try {
        payload = await authenticatedGet(url);
      } catch (err) {
        throw new ApiError(502, `myenergi: ${err.message}`);
      }
      const rows = findRows(payload, serial);
      for (const row of rows) {
        const start = new Date(Date.UTC(row.yr, row.mon - 1, row.dom, row.hr ?? 0, row.min ?? 0));
        // `h1b` is the per-minute energy in joules (firmware ≥ 2025). Older
        // firmware used `imp` for imported energy. Convert joules → kWh.
        const joules = Number(row.h1b);
        const imp = Number(row.imp);
        const kwh = Number.isFinite(joules) && joules > 0
          ? joules / 3_600_000
          : (Number.isFinite(imp) && imp > 0 ? imp / 3_600_000 : 0);
        intervals.push({ start: start.toISOString(), kwh });
      }
    }

    return { source: 'myenergi', serial: String(serial), intervals };
  }
};

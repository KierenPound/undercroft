/**
 * GET /api/usage — the dashboard's single data endpoint.
 *
 * Resolves the project from the token, decrypts each configured provider's
 * credentials, and fans out to the adapters. A failing provider is reported
 * inline so one broken source never blanks the whole page.
 * @module functions/api/usage
 */
import { json, fail, ApiError } from '../../src/lib/http.js';
import { Db } from '../../src/lib/supabase.js';
import { decryptJson } from '../../src/lib/crypto.js';
import { requireProject } from '../../src/lib/session.js';
import { KINDS } from '../../src/lib/providers.js';
import { getAdapter } from '../../src/adapters/registry.js';
import { API_VERSION } from '../../src/lib/version.js';

/** Default window when the caller supplies no range: the last 30 days. */
function defaultFrom() {
  const d = new Date();
  d.setUTCDate(d.getUTCDate() - 30);
  return d.toISOString();
}

function ukDate(date) {
  const parts = new Intl.DateTimeFormat('en-GB', {
    timeZone: 'Europe/London',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit'
  }).formatToParts(date);
  const get = (type) => parts.find((part) => part.type === type)?.value;
  return `${get('year')}-${get('month')}-${get('day')}`;
}

function ukMidnightIso(dateString) {
  const [year, month, day] = dateString.split('-').map(Number);
  const target = Date.UTC(year, month - 1, day);
  let instant = target;
  const formatter = new Intl.DateTimeFormat('en-GB', {
    timeZone: 'Europe/London',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
    second: '2-digit',
    hourCycle: 'h23'
  });
  for (let attempt = 0; attempt < 3; attempt += 1) {
    const parts = Object.fromEntries(formatter.formatToParts(new Date(instant))
      .filter((part) => part.type !== 'literal')
      .map((part) => [part.type, Number(part.value)]));
    const represented = Date.UTC(
      parts.year, parts.month - 1, parts.day, parts.hour, parts.minute, parts.second
    );
    instant += target - represented;
  }
  return new Date(instant).toISOString();
}

/**
 * @param {EventContext} context
 * @returns {Promise<Response>}
 */
export async function onRequestGet(context) {
  const { request, env } = context;
  try {
    const db = new Db(env);
    const project = await requireProject(db, request);

    const url = new URL(request.url);
    const fromIso = url.searchParams.get('from') || defaultFrom();
    const toIso = url.searchParams.get('to') || new Date().toISOString();
    const today = ukDate(new Date());
    const tomorrowDate = new Date(`${today}T00:00:00Z`);
    tomorrowDate.setUTCDate(tomorrowDate.getUTCDate() + 1);
    const yesterdayDate = new Date(`${today}T00:00:00Z`);
    yesterdayDate.setUTCDate(yesterdayDate.getUTCDate() - 1);
    const todayStartMs = Date.parse(ukMidnightIso(today));
    const tomorrowStartMs = Date.parse(ukMidnightIso(ukDate(tomorrowDate)));
    const yesterdayStartMs = Date.parse(ukMidnightIso(ukDate(yesterdayDate)));
    const requestedStartMs = Date.parse(fromIso);
    const requestedEndMs = Date.parse(toIso);
    const homeMiniFromIso = requestedStartMs < tomorrowStartMs && requestedEndMs > todayStartMs
      ? new Date(Math.max(todayStartMs, requestedStartMs)).toISOString()
      : null;
    const homeMiniGasFallbackFromIso = requestedStartMs >= yesterdayStartMs
      && requestedStartMs < todayStartMs
      && requestedEndMs > requestedStartMs
      && requestedEndMs <= todayStartMs
      ? fromIso
      : null;

    const providers = project.providers ?? {};
    /** @type {Record<string, object>} */
    const data = {};

    for (const kind of KINDS) {
      const entry = providers[kind];
      if (!entry?.adapter) continue;
      if (entry.adapter === 'hanchu' && !homeMiniFromIso) continue;
      try {
        const adapter = getAdapter(entry.adapter);
        const creds = entry.creds ? await decryptJson(env.CREDS_KEY, entry.creds) : {};
        const config = entry.config && typeof entry.config === 'object' ? entry.config : {};
        data[kind] = await adapter.fetch({ ...config, ...creds }, {
          fromIso,
          toIso,
          ...(entry.adapter === 'octopus' && homeMiniFromIso ? { homeMiniFromIso } : {}),
          ...(entry.adapter === 'octopus' && homeMiniGasFallbackFromIso
            ? { homeMiniGasFallbackFromIso }
            : {})
        });
      } catch (err) {
        data[kind] = { source: entry.adapter, error: err.message };
      }
    }

    await db.touchProject(project.id);

    return json({
      ok: true,
      apiVersion: API_VERSION,
      project: { id: project.id, name: project.customer_name ?? null, settings: project.settings ?? {} },
      from: fromIso,
      to: toIso,
      data
    });
  } catch (err) {
    return fail(err.status || 500, err.message || 'Unexpected error.');
  }
}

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

/** Default window when the caller supplies no range: the last 30 days. */
function defaultFrom() {
  const d = new Date();
  d.setUTCDate(d.getUTCDate() - 30);
  return d.toISOString();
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

    const providers = project.providers ?? {};
    /** @type {Record<string, object>} */
    const data = {};

    for (const kind of KINDS) {
      const entry = providers[kind];
      if (!entry?.adapter) continue;
      try {
        const adapter = getAdapter(entry.adapter);
        const creds = entry.creds ? await decryptJson(env.CREDS_KEY, entry.creds) : {};
        const config = entry.config && typeof entry.config === 'object' ? entry.config : {};
        data[kind] = await adapter.fetch({ ...config, ...creds }, { fromIso, toIso });
      } catch (err) {
        data[kind] = { source: entry.adapter, error: err.message };
      }
    }

    await db.touchProject(project.id);

    return json({
      ok: true,
      project: { id: project.id, name: project.customer_name ?? null, settings: project.settings ?? {} },
      from: fromIso,
      to: toIso,
      data
    });
  } catch (err) {
    return fail(err.status || 500, err.message || 'Unexpected error.');
  }
}

/**
 * GET  /api/admin/projects — list every customer project.
 * POST /api/admin/projects — create a project and return its token.
 *
 * Installer-only; guarded by the `X-Admin-Password` header.
 * @module functions/api/admin/projects
 */
import { json, fail, readJson } from '../../../src/lib/http.js';
import { Db } from '../../../src/lib/supabase.js';
import { requireAdmin } from '../../../src/lib/auth.js';
import { newToken } from '../../../src/lib/token.js';
import { encodeProviders } from '../../../src/lib/providers.js';

/**
 * Admin view of a project: includes the token (installers hand these out) but
 * never the credential ciphertext.
 * @param {any} project
 * @returns {object}
 */
function adminView(project) {
  const providers = {};
  for (const [kind, entry] of Object.entries(project.providers ?? {})) {
    providers[kind] = { adapter: entry.adapter ?? null, configured: Boolean(entry.creds) };
  }
  return {
    id: project.id,
    token: project.token,
    customer_name: project.customer_name ?? null,
    providers,
    settings: project.settings ?? {},
    created_at: project.created_at,
    last_used_at: project.last_used_at ?? null,
    revoked_at: project.revoked_at ?? null
  };
}

/**
 * @param {EventContext} context
 * @returns {Promise<Response>}
 */
export async function onRequestGet(context) {
  try {
    requireAdmin(context.request, context.env);
    const db = new Db(context.env);
    const rows = await db.listProjects();
    return json({ ok: true, projects: rows.map(adminView) });
  } catch (err) {
    return fail(err.status || 500, err.message || 'Unexpected error.');
  }
}

/**
 * @param {EventContext} context
 * @returns {Promise<Response>}
 */
export async function onRequestPost(context) {
  try {
    requireAdmin(context.request, context.env);
    const db = new Db(context.env);
    const body = await readJson(context.request);

    const row = {
      token: newToken(),
      customer_name: body.customer_name ? String(body.customer_name) : null,
      settings: body.settings && typeof body.settings === 'object' ? body.settings : {},
      providers: body.providers
        ? await encodeProviders(context.env.CREDS_KEY, body.providers, {})
        : {}
    };

    const created = await db.createProject(row);
    return json({ ok: true, project: adminView(created) }, 201);
  } catch (err) {
    return fail(err.status || 500, err.message || 'Unexpected error.');
  }
}

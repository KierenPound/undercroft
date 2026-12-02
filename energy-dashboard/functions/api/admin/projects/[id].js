/**
 * PUT    /api/admin/projects/:id — update a customer (name, settings, creds).
 * DELETE /api/admin/projects/:id — revoke a customer's token (keeps the row).
 *
 * Installer-only; guarded by the `X-Admin-Password` header.
 * @module functions/api/admin/projects/[id]
 */
import { json, fail, readJson, ApiError } from '../../../../src/lib/http.js';
import { Db } from '../../../../src/lib/supabase.js';
import { requireAdmin } from '../../../../src/lib/auth.js';
import { encodeProviders } from '../../../../src/lib/providers.js';

/**
 * @param {EventContext} context
 * @returns {Promise<Response>}
 */
export async function onRequestPut(context) {
  try {
    requireAdmin(context.request, context.env);
    const db = new Db(context.env);
    const id = context.params.id;

    const project = await db.projectById(id);
    if (!project) throw new ApiError(404, 'No such project.');

    const body = await readJson(context.request);
    /** @type {object} */
    const patch = {};
    if (typeof body.customer_name === 'string') patch.customer_name = body.customer_name;
    if (body.settings && typeof body.settings === 'object') patch.settings = body.settings;
    if (body.providers && typeof body.providers === 'object') {
      patch.providers = await encodeProviders(context.env.CREDS_KEY, body.providers, project.providers);
    }
    if ('revoked' in body) patch.revoked_at = body.revoked ? new Date().toISOString() : null;

    if (Object.keys(patch).length === 0) throw new ApiError(400, 'Nothing to update.');

    const updated = await db.updateProject(id, patch);
    return json({ ok: true, project: { id: updated.id, revoked_at: updated.revoked_at ?? null } });
  } catch (err) {
    return fail(err.status || 500, err.message || 'Unexpected error.');
  }
}

/**
 * @param {EventContext} context
 * @returns {Promise<Response>}
 */
export async function onRequestDelete(context) {
  try {
    requireAdmin(context.request, context.env);
    const db = new Db(context.env);
    const updated = await db.updateProject(context.params.id, { revoked_at: new Date().toISOString() });
    if (!updated) throw new ApiError(404, 'No such project.');
    return json({ ok: true, revoked: true, id: updated.id });
  } catch (err) {
    return fail(err.status || 500, err.message || 'Unexpected error.');
  }
}

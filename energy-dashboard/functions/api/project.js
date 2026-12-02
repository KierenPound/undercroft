/**
 * GET  /api/project — the customer's own non-secret settings.
 * PUT  /api/project — the customer updating their own details/credentials.
 * @module functions/api/project
 */
import { json, fail, readJson, ApiError } from '../../src/lib/http.js';
import { Db } from '../../src/lib/supabase.js';
import { requireProject, publicView } from '../../src/lib/session.js';
import { encodeProviders } from '../../src/lib/providers.js';

/**
 * @param {EventContext} context
 * @returns {Promise<Response>}
 */
export async function onRequestGet(context) {
  try {
    const db = new Db(context.env);
    const project = await requireProject(db, context.request);
    return json({ ok: true, project: await publicView(project, context.env.CREDS_KEY) });
  } catch (err) {
    return fail(err.status || 500, err.message || 'Unexpected error.');
  }
}

/**
 * @param {EventContext} context
 * @returns {Promise<Response>}
 */
export async function onRequestPut(context) {
  try {
    const db = new Db(context.env);
    const project = await requireProject(db, context.request);
    const body = await readJson(context.request);

    /** @type {object} */
    const patch = {};
    if (body.settings && typeof body.settings === 'object') {
      patch.settings = body.settings;
    }
    if (body.providers && typeof body.providers === 'object') {
      patch.providers = await encodeProviders(context.env.CREDS_KEY, body.providers, project.providers);
    }
    if (Object.keys(patch).length === 0) {
      throw new ApiError(400, 'Nothing to update — send `settings` and/or `providers`.');
    }

    const updated = await db.updateProject(project.id, patch);
    return json({ ok: true, project: await publicView(updated, context.env.CREDS_KEY) });
  } catch (err) {
    return fail(err.status || 500, err.message || 'Unexpected error.');
  }
}

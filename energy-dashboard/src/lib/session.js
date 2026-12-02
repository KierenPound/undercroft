/**
 * Resolve the calling project from its token.
 * @module lib/session
 */
import { ApiError } from './http.js';

/**
 * @param {Request} request
 * @returns {string}
 */
export function tokenFrom(request) {
  const token = request.headers.get('X-Project-Token');
  if (!token) throw new ApiError(401, 'Missing X-Project-Token header.');
  return token;
}

/**
 * @param {import('./supabase.js').Db} db
 * @param {Request} request
 * @returns {Promise<any>} The project row.
 */
export async function requireProject(db, request) {
  const project = await db.projectByToken(tokenFrom(request));
  if (!project) throw new ApiError(404, 'Unknown project token.');
  if (project.revoked_at) throw new ApiError(403, 'This project has been revoked.');
  return project;
}

/**
 * Strip credentials from a project row before it is returned to a browser.
 * @param {any} project
 * @returns {{id: string, name: string|null, settings: object, providers: Record<string, {adapter: string, configured: boolean}>}}
 */
export function publicView(project) {
  const providers = {};
  for (const [kind, entry] of Object.entries(project.providers ?? {})) {
    providers[kind] = { adapter: entry.adapter ?? null, configured: Boolean(entry.creds) };
  }
  return {
    id: project.id,
    name: project.customer_name ?? null,
    settings: project.settings ?? {},
    providers
  };
}

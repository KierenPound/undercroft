/**
 * Resolve the calling project from its token.
 * @module lib/session
 */
import { ApiError } from './http.js';
import { decryptJson } from './crypto.js';
import { CONFIG_KEYS } from './providers.js';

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
 * Non-secret `config` values are returned so the page can pre-fill fields.
 * If `credsKey` is provided, old projects that bundled config inside `creds`
 * are migrated in-memory so their non-secret values are still displayed.
 * @param {any} project
 * @param {string} [credsKey]
 * @returns {Promise<{id: string, name: string|null, settings: object, providers: Record<string, {adapter: string, configured: boolean, config?: object}>}>}
 */
export async function publicView(project, credsKey) {
  const providers = {};
  for (const [kind, entry] of Object.entries(project.providers ?? {})) {
    let config = entry.config && typeof entry.config === 'object' ? { ...entry.config } : {};
    // Migration: pull known non-secret keys out of the encrypted creds blob.
    if (credsKey && entry.creds) {
      try {
        const creds = await decryptJson(credsKey, entry.creds);
        for (const key of (CONFIG_KEYS[kind] || [])) {
          if (creds[key] !== undefined && config[key] === undefined) {
            config[key] = creds[key];
          }
        }
      } catch { /* ignore decryption failures */ }
    }
    providers[kind] = {
      adapter: entry.adapter ?? null,
      configured: Boolean(entry.creds),
      ...(Object.keys(config).length ? { config } : {})
    };
  }
  return {
    id: project.id,
    name: project.customer_name ?? null,
    settings: project.settings ?? {},
    providers
  };
}

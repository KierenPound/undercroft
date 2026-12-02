/**
 * Installer authentication.
 *
 * A single hardcoded password for now (see SPEC §7), held only in the Worker
 * secret `ADMIN_PASSWORD` and checked server-side — it never reaches the page.
 * @module lib/auth
 */
import { ApiError } from './http.js';

/**
 * @param {Request} request
 * @param {{ADMIN_PASSWORD?: string}} env
 * @throws {ApiError} 401 when the header is missing or wrong.
 */
export function requireAdmin(request, env) {
  if (!env.ADMIN_PASSWORD) {
    throw new ApiError(500, 'ADMIN_PASSWORD is not configured on the server.');
  }
  const supplied = request.headers.get('X-Admin-Password');
  if (!supplied || supplied !== env.ADMIN_PASSWORD) {
    throw new ApiError(401, 'Installer password is required.');
  }
}

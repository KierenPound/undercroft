/**
 * JSON, CORS and error helpers shared by every /api route.
 * @module lib/http
 */

export const CORS_HEADERS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, POST, PUT, DELETE, OPTIONS',
  'Access-Control-Allow-Headers': 'Content-Type, X-Project-Token, X-Admin-Password',
  'Access-Control-Max-Age': '86400'
};

/** An error carrying an HTTP status, so routes can surface it verbatim. */
export class ApiError extends Error {
  /**
   * @param {number} status
   * @param {string} message
   */
  constructor(status, message) {
    super(message);
    this.name = 'ApiError';
    this.status = status;
  }
}

/**
 * Build a JSON response. Secrets are never included — callers pass only the
 * fields they intend the browser to see.
 * @param {unknown} data
 * @param {number} [status]
 * @returns {Response}
 */
export function json(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store', ...CORS_HEADERS }
  });
}

/**
 * @param {number} status
 * @param {string} message
 * @returns {Response}
 */
export function fail(status, message) {
  return json({ ok: false, error: message }, status);
}

/** @returns {Response} */
export function preflight() {
  return new Response(null, { status: 204, headers: CORS_HEADERS });
}

/**
 * Parse a request body as JSON.
 * @param {Request} request
 * @returns {Promise<any>}
 */
export async function readJson(request) {
  try {
    return await request.json();
  } catch {
    throw new ApiError(400, 'Body must be valid JSON.');
  }
}

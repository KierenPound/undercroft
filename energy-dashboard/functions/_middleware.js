/**
 * CORS is handled once, here: a preflight short-circuit plus CORS headers
 * stamped onto every response from the functions below.
 * @module functions/_middleware
 */
import { CORS_HEADERS, preflight } from '../src/lib/http.js';

/**
 * @param {EventContext} context
 * @returns {Promise<Response>}
 */
export async function onRequest(context) {
  if (context.request.method === 'OPTIONS') return preflight();

  const response = await context.next();
  const headers = new Headers(response.headers);
  for (const [key, value] of Object.entries(CORS_HEADERS)) headers.set(key, value);
  return new Response(response.body, { status: response.status, headers });
}

/**
 * POST /api/octopus/account — look up gas meter details for the project.
 * The Octopus API key remains encrypted at rest and is never returned.
 * @module functions/api/octopus/account
 */
import { ApiError, fail, json, readJson } from '../../../src/lib/http.js';
import { decryptJson } from '../../../src/lib/crypto.js';
import { Db } from '../../../src/lib/supabase.js';
import { requireProject } from '../../../src/lib/session.js';
import { fetchAccountGasMeters } from '../../../src/adapters/octopus.js';

/**
 * @param {EventContext} context
 * @returns {Promise<Response>}
 */
export async function onRequestPost(context) {
  try {
    const db = new Db(context.env);
    const project = await requireProject(db, context.request);
    const body = await readJson(context.request);
    const accountNumber = String(body?.accountNumber ?? '').trim();
    if (!/^[A-Za-z0-9-]{3,64}$/.test(accountNumber)) {
      throw new ApiError(400, 'Enter a valid Octopus account number.');
    }

    const energy = project.providers?.energy;
    if (!energy?.creds) {
      throw new ApiError(400, 'Save your Octopus API key before looking up account details.');
    }
    const credentials = await decryptJson(context.env.CREDS_KEY, energy.creds);
    const gasMeters = await fetchAccountGasMeters({
      apiKey: credentials.apiKey,
      accountNumber
    });
    if (!gasMeters.length) {
      throw new ApiError(404, 'No gas meters were found on that Octopus account.');
    }

    return json({ ok: true, gasMeters });
  } catch (error) {
    return fail(error.status || 500, error.message || 'Unable to look up Octopus account.');
  }
}

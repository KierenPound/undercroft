/**
 * POST /api/sample — record one battery snapshot.
 *
 * Called by the Mac's launchd sampler (tools/energy-sample) at fixed points in
 * the evening. The Worker reads the battery itself and writes the row, so the
 * machine taking the sample needs only the project token — never the Hanchu
 * credentials or the Supabase service-role key.
 *
 * Sampling exists because Hanchu keeps no history: the reading is a live
 * snapshot, so yesterday's 19:00 state of charge cannot be fetched later.
 * @module functions/api/sample
 */
import { json, fail, ApiError } from '../../src/lib/http.js';
import { Db } from '../../src/lib/supabase.js';
import { decryptJson } from '../../src/lib/crypto.js';
import { requireProject } from '../../src/lib/session.js';
import { getAdapter } from '../../src/adapters/registry.js';

/**
 * @param {EventContext} context
 * @returns {Promise<Response>}
 */
export async function onRequestPost(context) {
  try {
    const db = new Db(context.env);
    const project = await requireProject(db, context.request);

    const entry = project.providers?.battery;
    if (!entry?.adapter) {
      throw new ApiError(400, 'This project has no battery provider configured.');
    }
    if (entry.adapter !== 'hanchu') {
      throw new ApiError(400, `Sampling is only implemented for hanchu (got "${entry.adapter}").`);
    }

    const adapter = getAdapter(entry.adapter);
    const creds = entry.creds ? await decryptJson(context.env.CREDS_KEY, entry.creds) : {};
    const config = entry.config && typeof entry.config === 'object' ? entry.config : {};
    const battery = await adapter.fetch({ ...config, ...creds });

    const sample = await db.insertSample({
      project_id: project.id,
      captured_at: new Date().toISOString(),
      soc: battery.soc ?? null,
      battery_power_w: battery.batteryPowerW ?? null,
      pv_power_w: battery.pvPowerW ?? null,
      grid_power_w: battery.gridPowerW ?? null,
      load_power_w: battery.loadPowerW ?? null,
      charge_today_kwh: battery.chargeTodayKwh ?? null,
      discharge_today_kwh: battery.dischargeTodayKwh ?? null
    });

    return json({ ok: true, sample });
  } catch (err) {
    return fail(err.status || 500, err.message || 'Unexpected error.');
  }
}

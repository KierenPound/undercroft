import test from 'node:test';
import assert from 'node:assert/strict';

import { onRequestPost } from '../functions/api/sample.js';
import { encryptJson } from '../src/lib/crypto.js';

const CREDS_KEY = 'test-provider-credentials-key';
const json = (body) =>
  new Response(JSON.stringify(body), { headers: { 'Content-Type': 'application/json' } });

/** One project with an optional Hanchu battery provider, plus a fetch mock. */
async function callSample({ withBattery = true, adapter = 'hanchu' } = {}) {
  const requests = [];
  const providers = {};
  if (withBattery) {
    providers.battery = {
      adapter,
      config: { account: 'test@example.com', sn: 'SN1' },
      creds: await encryptJson(CREDS_KEY, { password: 'test-password' })
    };
  }
  const project = { id: 'project-1', customer_name: 'Test', settings: {}, providers };

  globalThis.fetch = async (url, options = {}) => {
    const requestedUrl = String(url);
    requests.push({ url: requestedUrl, options });
    if (requestedUrl.includes('/rest/v1/energy_projects?token=')) return json([project]);
    if (requestedUrl.includes('/rest/v1/energy_samples')) {
      return json([{ id: 1, project_id: 'project-1', ...JSON.parse(options.body) }]);
    }
    if (requestedUrl.includes('/gateway/identify/auth/token')) {
      return json({ success: true, data: 'tok-123' });
    }
    if (requestedUrl.includes('/gateway/app/ha/getDeviceStatus')) {
      return json({ success: true, data: {
        batSoc: 0.425,
        batP: -1200, batPUnit: 'W',
        pvTtPwr: 0, pvTtPwrUnit: 'W',
        meterPPwr: 300, meterPPwrUnit: 'W',
        loadPwr: 1500, loadPwrUnit: 'W'
      } });
    }
    if (requestedUrl.includes('/gateway/app/ha/getDeviceStatistics')) {
      return json({ success: true, data: { batCharge: 5.1, batDisCharge: 3.2 } });
    }
    throw new Error(`Unexpected test request: ${requestedUrl}`);
  };

  const response = await onRequestPost({
    request: new Request('https://dashboard.test/api/sample', {
      method: 'POST',
      headers: { 'X-Project-Token': 'project-token' }
    }),
    env: {
      SUPABASE_URL: 'https://supabase.test',
      SUPABASE_SERVICE_ROLE_KEY: 'service-role',
      CREDS_KEY
    }
  });

  return { response, requests };
}

test('sample route reads the battery and records one row', async () => {
  const { response, requests } = await callSample();
  const payload = await response.json();
  const insert = requests.find(({ url }) => url.includes('/rest/v1/energy_samples'));

  assert.equal(response.status, 200);
  assert.equal(payload.ok, true);
  assert.ok(insert, 'expected an insert into energy_samples');
  assert.equal(insert.options.method, 'POST');

  const row = JSON.parse(insert.options.body);
  assert.equal(row.project_id, 'project-1');
  assert.equal(row.soc, 42.5);
  assert.equal(row.battery_power_w, -1200);
  assert.equal(row.grid_power_w, 300);
  assert.equal(row.load_power_w, 1500);
  assert.equal(row.charge_today_kwh, 5.1);
  assert.equal(row.discharge_today_kwh, 3.2);
  assert.ok(Date.parse(row.captured_at), 'captured_at must be an ISO instant');
});

test('sample route rejects a project with no battery provider', async () => {
  const { response, requests } = await callSample({ withBattery: false });
  const payload = await response.json();

  assert.equal(response.status, 400);
  assert.match(payload.error, /no battery provider/);
  assert.equal(requests.some(({ url }) => url.includes('/rest/v1/energy_samples')), false);
});

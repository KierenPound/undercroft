import test from 'node:test';
import assert from 'node:assert/strict';

import {
  productCodeFromTariff,
  fetchConsumption,
  fetchRates,
  octopusAdapter
} from '../src/adapters/octopus.js';
import { hanchuAdapter } from '../src/adapters/hanchu.js';
import { getAdapter, adapterIds } from '../src/adapters/registry.js';

const json = (body, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });

test('productCodeFromTariff extracts the product from a tariff code', () => {
  assert.equal(productCodeFromTariff('E-1R-GO-22-11-01-A'), 'GO-22-11-01');
  assert.equal(productCodeFromTariff('E-1R-AGILE-24-04-01-A'), 'AGILE-24-04-01');
  assert.equal(productCodeFromTariff(''), '');
  assert.equal(productCodeFromTariff('nonsense'), '');
});

test('fetchConsumption follows the pagination link', async () => {
  const calls = [];
  globalThis.fetch = async (url) => {
    calls.push(String(url));
    return calls.length === 1
      ? json({
          results: [{ interval_start: '2025-01-01T00:00:00Z', interval_end: '2025-01-01T00:30:00Z', consumption: 0.5 }],
          next: 'https://api.octopus.energy/v1/next-page'
        })
      : json({
          results: [{ interval_start: '2025-01-01T00:30:00Z', interval_end: '2025-01-01T01:00:00Z', consumption: 0.25 }],
          next: null
        });
  };

  const rows = await fetchConsumption({ apiKey: 'sk', mpan: '1', serial: 'S', fromIso: 'a', toIso: 'b' });

  assert.equal(calls.length, 2);
  assert.equal(rows.length, 2);
  assert.deepEqual(rows[0], {
    start: '2025-01-01T00:00:00Z',
    end: '2025-01-01T00:30:00Z',
    kwh: 0.5
  });
});

test('fetchRates tolerates a missing night-rate endpoint', async () => {
  globalThis.fetch = async (url) =>
    String(url).includes('/night-unit-rates/')
      ? json({ detail: 'Not found.' }, 404)
      : json({ results: [{ valid_from: 'x', valid_to: null, value_inc_vat: 24.5 }] });

  const rates = await fetchRates({
    apiKey: 'sk',
    productCode: 'GO-22-11-01',
    tariffCode: 'E-1R-GO-22-11-01-A',
    fromIso: 'a',
    toIso: 'b'
  });

  assert.equal(rates.standard.length, 1);
  assert.equal(rates.standard[0].value_inc_vat, 24.5);
  assert.deepEqual(rates.night, []);
});

test('octopus adapter demands an API key before calling out', async () => {
  await assert.rejects(
    () => octopusAdapter.fetch({}, { fromIso: 'a', toIso: 'b' }),
    /apiKey is required/
  );
});

test('hanchu adapter normalises SOC, power units and today counters', async () => {
  const responses = {
    '/gateway/identify/auth/token': { success: true, data: 'tok-123' },
    '/gateway/app/ha/getDeviceStatus': {
      success: true,
      data: { batSoc: 0.875, batP: -3.2, batPUnit: 'kW', loadPwr: 450, loadPwrUnit: 'W' }
    },
    '/gateway/app/ha/getDeviceStatistics': { success: true, data: { batCharge: 4.2, batDisCharge: 3.1 } }
  };
  globalThis.fetch = async (url) => json(responses[new URL(url).pathname] ?? {});

  const battery = await hanchuAdapter.fetch({ account: 'a', password: 'p', sn: 'SN1' });

  assert.equal(battery.soc, 87.5);
  assert.equal(battery.batteryPowerW, -3200);
  assert.equal(battery.loadPowerW, 450);
  assert.equal(battery.chargeTodayKwh, 4.2);
  assert.equal(battery.dischargeTodayKwh, 3.1);
});

test('hanchu adapter requires credentials', async () => {
  await assert.rejects(() => hanchuAdapter.fetch({}), /account and password/);
});

test('registry resolves the known adapters and rejects unknown ids', () => {
  assert.deepEqual(adapterIds().sort(), ['hanchu', 'myenergi', 'octopus']);
  assert.equal(getAdapter('octopus').kind, 'energy');
  assert.equal(getAdapter('hanchu').kind, 'battery');
  assert.equal(getAdapter('myenergi').kind, 'ev');
  assert.throws(() => getAdapter('nope'), /Unknown provider/);
});

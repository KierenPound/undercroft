import test from 'node:test';
import assert from 'node:assert/strict';

import {
  productCodeFromTariff,
  extractGasMeters,
  fetchAccountGasMeters,
  fetchConsumption,
  fetchGasConsumption,
  fetchRates,
  fetchGasRates,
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

test('extractGasMeters finds the active gas meter and tariff in an account response', () => {
  const meters = extractGasMeters({
    properties: [{
      gas_meter_points: [{
        mprn: '1234567890',
        meters: [{
          serial_number: 'GAS123',
          agreements: [
            { tariff_code: 'G-OLD', valid_from: '2023-01-01T00:00:00Z', valid_to: '2024-01-01T00:00:00Z' },
            { tariff_code: 'G-CURRENT', valid_from: '2024-01-01T00:00:00Z', valid_to: null }
          ]
        }]
      }]
    }]
  }, Date.parse('2025-01-01T00:00:00Z'));

  assert.deepEqual(meters, [{
    mprn: '1234567890',
    serial: 'GAS123',
    tariffCode: 'G-CURRENT'
  }]);
});

test('fetchAccountGasMeters calls the authenticated account endpoint', async () => {
  let requestedUrl = '';
  let authorization = '';
  globalThis.fetch = async (url, options) => {
    requestedUrl = String(url);
    authorization = options.headers.Authorization;
    return json({
      properties: [{
        gas_meter_points: [{
          mprn: '1234567890',
          meters: [{ serial_number: 'GAS123', agreements: [{ tariff_code: 'G-TARIFF' }] }]
        }]
      }]
    });
  };

  const meters = await fetchAccountGasMeters({ apiKey: 'sk_test', accountNumber: 'A-TEST123' });

  assert.match(requestedUrl, /\/accounts\/A-TEST123\/$/);
  assert.equal(authorization, `Basic ${btoa('sk_test:')}`);
  assert.equal(meters[0].mprn, '1234567890');
  assert.equal(meters[0].serial, 'GAS123');
  assert.equal(meters[0].tariffCode, 'G-TARIFF');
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

test('fetchGasConsumption converts cubic metres to billable kWh', async () => {
  let requestedUrl = '';
  globalThis.fetch = async (url) => {
    requestedUrl = String(url);
    return json({
      results: [{
        interval_start: '2025-01-01T00:00:00Z',
        interval_end: '2025-01-01T00:30:00Z',
        consumption: 1.2
      }],
      next: null
    });
  };

  const rows = await fetchGasConsumption({
    apiKey: 'sk',
    mprn: '1234567890',
    serial: 'GAS1',
    fromIso: 'a',
    toIso: 'b',
    unit: 'm3'
  });

  assert.match(requestedUrl, /gas-meter-points\/1234567890\/meters\/GAS1\/consumption/);
  assert.equal(rows[0].rawConsumption, 1.2);
  assert.equal(rows[0].kwh, Math.round(1.2 * (1.02264 * 39.4 / 3.6) * 1000) / 1000);
});

test('fetchGasConsumption leaves SMETS1 kWh readings unchanged', async () => {
  globalThis.fetch = async () => json({
    results: [{
      interval_start: '2025-01-01T00:00:00Z',
      interval_end: '2025-01-01T00:30:00Z',
      consumption: 0.42
    }],
    next: null
  });

  const rows = await fetchGasConsumption({
    apiKey: 'sk', mprn: '123', serial: 'GAS1', fromIso: 'a', toIso: 'b', unit: 'kwh'
  });

  assert.equal(rows[0].kwh, 0.42);
});

test('fetchGasRates retrieves unit rates and standing charges', async () => {
  const requestedUrls = [];
  globalThis.fetch = async (url) => {
    requestedUrls.push(String(url));
    return json({ results: [{ valid_from: '2025-01-01T00:00:00Z', valid_to: null, value_inc_vat: 6.5 }] });
  };

  const rates = await fetchGasRates({
    apiKey: 'sk',
    productCode: 'VARIABLE-24-04-03',
    tariffCode: 'G-1R-VARIABLE-24-04-03-A',
    fromIso: 'a',
    toIso: 'b'
  });

  assert.equal(rates.unit[0].value_inc_vat, 6.5);
  assert.equal(rates.standing[0].value_inc_vat, 6.5);
  assert.ok(requestedUrls.some((url) => url.includes('/gas-tariffs/') && url.includes('/standard-unit-rates/')));
  assert.ok(requestedUrls.some((url) => url.includes('/gas-tariffs/') && url.includes('/standing-charges/')));
});

test('octopus adapter fetches gas when electricity meter details are absent', async () => {
  globalThis.fetch = async (url) => {
    assert.match(String(url), /gas-meter-points/);
    return json({
      results: [{
        interval_start: '2025-01-01T00:00:00Z',
        interval_end: '2025-01-01T00:30:00Z',
        consumption: 1
      }],
      next: null
    });
  };

  const result = await octopusAdapter.fetch({
    apiKey: 'sk',
    gasMprn: '123',
    gasSerial: 'GAS1',
    gasUnit: 'm3'
  }, { fromIso: 'a', toIso: 'b' });

  assert.match(result.error, /electricity MPAN and meter serial/);
  assert.equal(result.gas.intervals[0].kwh, Math.round((1.02264 * 39.4 / 3.6) * 1000) / 1000);
});

test('a gas endpoint failure does not discard electricity readings', async () => {
  globalThis.fetch = async (url) => {
    if (String(url).includes('/gas-meter-points/')) {
      return new Response('', { status: 404 });
    }
    return json({
      results: [{
        interval_start: '2025-01-01T00:00:00Z',
        interval_end: '2025-01-01T00:30:00Z',
        consumption: 0.25
      }],
      next: null
    });
  };

  const result = await octopusAdapter.fetch({
    apiKey: 'sk',
    mpan: '123',
    serial: 'ELEC1',
    gasMprn: '456',
    gasSerial: 'GAS1'
  }, { fromIso: 'a', toIso: 'b' });

  assert.equal(result.intervals[0].kwh, 0.25);
  assert.match(result.gas.error, /HTTP 404/);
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

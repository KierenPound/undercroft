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
  fetchHomeMiniTelemetry,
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
        agreements: [
          { tariff_code: 'G-OLD', valid_from: '2023-01-01T00:00:00Z', valid_to: '2024-01-01T00:00:00Z' },
          { tariff_code: 'G-CURRENT', valid_from: '2024-01-01T00:00:00Z', valid_to: null }
        ],
        meters: [{ serial_number: 'GAS123' }]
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

test('Home Mini telemetry authenticates, matches both meters, and normalises Wh to kWh', async () => {
  const requests = [];
  const readAt = '2025-01-01T00:00:00Z';
  globalThis.fetch = async (url, options) => {
    const body = JSON.parse(options.body);
    requests.push({ url: String(url), body, headers: options.headers });
    if (body.query.includes('obtainKrakenToken')) {
      return json({ data: { obtainKrakenToken: { token: 'short-lived-jwt' } } });
    }
    if (body.query.includes('HomeMiniDevices')) {
      return json({ data: { account: {
        electricityAgreements: [{
          meterPoint: { mpan: '123', meters: [{
            serialNumber: 'ELEC1', smartDevices: [{ deviceId: '00-11-22-33-44-55-66-77' }]
          }] }
        }],
        gasAgreements: [{
          meterPoint: { mprn: '456', meters: [{
            serialNumber: 'GAS1', smartDevices: [{ deviceId: 'AA-BB-CC-DD-EE-FF-00-11' }]
          }] }
        }]
      } } });
    }
    return json({ data: {
      electricity: [
        { readAt, consumptionDelta: 1250 },
        { readAt: '2025-01-01T00:30:00Z', consumptionDelta: 600 }
      ],
      gas: [{ readAt, consumptionDelta: 450 }]
    } });
  };

  const result = await fetchHomeMiniTelemetry({
    apiKey: 'sk_test',
    accountNumber: 'A-TEST123',
    mpan: '123',
    serial: 'ELEC1',
    gasMprn: '456',
    gasSerial: 'GAS1',
    fromIso: readAt,
    toIso: '2025-01-01T01:00:00Z'
  });

  assert.equal(requests.length, 3);
  assert.equal(requests[0].headers.Authorization, undefined);
  assert.equal(requests[1].headers.Authorization, 'JWT short-lived-jwt');
  assert.equal(requests[2].headers.Authorization, 'JWT short-lived-jwt');
  assert.equal(requests[2].body.variables.end <= new Date().toISOString(), true);
  assert.equal(result.electricity.intervals[0].kwh, 1.25);
  assert.equal(result.gas.intervals[0].kwh, 0.45);
  assert.equal(result.gas.intervals[0].source, 'home-mini');
  assert.equal(result.gas.intervals[0].rawConsumption, undefined);
  assert.equal(Date.parse(result.electricity.intervals[0].start), Date.parse(readAt));
  assert.equal(Date.parse(result.electricity.intervals[0].end) - Date.parse(result.electricity.intervals[0].start), 30 * 60 * 1000);
  assert.equal(Date.parse(result.electricity.intervals[1].start), Date.parse('2025-01-01T00:30:00Z'));
  assert.equal(result.electricity.intervals[1].kwh, 0.6);
});

test('Octopus adapter falls back to Home Mini gas intervals without REST gas conversion', async () => {
  const fromIso = '2025-01-01T00:00:00Z';
  const toIso = '2025-01-02T00:00:00Z';
  const readAt = '2025-01-01T00:30:00Z';
  const requests = [];
  globalThis.fetch = async (url, options = {}) => {
    const requestedUrl = String(url);
    requests.push({ url: requestedUrl, options });
    if (requestedUrl.includes('/graphql/')) {
      const body = JSON.parse(options.body);
      if (body.query.includes('obtainKrakenToken')) {
        return json({ data: { obtainKrakenToken: { token: 'jwt' } } });
      }
      if (body.query.includes('HomeMiniDevices')) {
        return json({ data: { account: { gasAgreements: [{
          meterPoint: { mprn: '456', meters: [{
            serialNumber: 'GAS1', smartDevices: [{ deviceId: 'AA-BB-CC-DD-EE-FF-00-11' }]
          }] }
        }] } } });
      }
      return json({ data: { gas: [{ readAt, consumptionDelta: 450 }] } });
    }
    return json({ results: [], next: null });
  };

  const result = await octopusAdapter.fetch({
    apiKey: 'sk',
    accountNumber: 'A-TEST123',
    gasMprn: '456',
    gasSerial: 'GAS1',
    gasUnit: 'm3'
  }, { fromIso, toIso, homeMiniGasFallbackFromIso: fromIso });

  const telemetryRequest = requests.find(({ url, options }) => url.includes('/graphql/')
    && JSON.parse(options.body).query.includes('gas: smartMeterTelemetry'));
  assert.ok(telemetryRequest);
  assert.equal(Date.parse(JSON.parse(telemetryRequest.options.body).variables.start), Date.parse(fromIso));
  assert.equal(Date.parse(JSON.parse(telemetryRequest.options.body).variables.end), Date.parse(toIso));
  assert.equal(result.gas.source, 'home-mini');
  assert.equal(result.gas.unit, 'kwh');
  assert.equal(result.gas.intervals[0].kwh, 0.45);
  assert.equal(result.gas.intervals[0].rawConsumption, undefined);
});

test('Home Mini partial GraphQL errors keep successful feeds and report the failed feed', async () => {
  const readAt = new Date(Date.now() - 60_000).toISOString();
  let call = 0;
  globalThis.fetch = async () => {
    call += 1;
    if (call === 1) return json({ data: { obtainKrakenToken: { token: 'jwt' } } });
    if (call === 2) return json({ data: { account: {
      electricityAgreements: [{
        meterPoint: { mpan: '123', meters: [{
          serialNumber: 'ELEC1', smartDevices: [{ deviceId: '00-11-22-33-44-55-66-77' }]
        }] }
      }],
      gasAgreements: []
    } } });
    return json({
      data: { electricity: [{ readAt, consumptionDelta: 750 }] },
      errors: [{ path: ['electricity'], message: 'Telemetry is delayed.' }]
    });
  };

  const result = await fetchHomeMiniTelemetry({
    apiKey: 'sk', accountNumber: 'A-TEST123', mpan: '123', serial: 'ELEC1',
    fromIso: new Date(Date.now() - 60 * 60 * 1000).toISOString(),
    toIso: new Date(Date.now() + 60 * 60 * 1000).toISOString()
  });

  assert.equal(result.electricity.intervals[0].kwh, 0.75);
  assert.equal(result.electricity.error, 'Telemetry is delayed.');
  assert.equal(result.gas.error, undefined);
});

test('Home Mini reports a configured meter without a paired device without fabricating readings', async () => {
  let call = 0;
  globalThis.fetch = async () => {
    call += 1;
    if (call === 1) return json({ data: { obtainKrakenToken: { token: 'jwt' } } });
    return json({ data: { account: {
      electricityAgreements: [{
        meterPoint: { mpan: '123', meters: [{ serialNumber: 'ELEC1', smartDevices: [] }] }
      }],
      gasAgreements: []
    } } });
  };

  const result = await fetchHomeMiniTelemetry({
    apiKey: 'sk', accountNumber: 'A-TEST123', mpan: '123', serial: 'ELEC1',
    fromIso: new Date(Date.now() - 60 * 60 * 1000).toISOString(),
    toIso: new Date().toISOString()
  });

  assert.equal(call, 2);
  assert.equal(result.electricity.live, false);
  assert.deepEqual(result.electricity.intervals, []);
  assert.match(result.electricity.error, /No paired Home Mini device/);
  assert.equal(result.gas.error, undefined);
});

test('Octopus adapter requests Home Mini only when the usage route supplies a Today window', async () => {
  const requests = [];
  const readAt = new Date(Date.now() - 60_000).toISOString();
  globalThis.fetch = async (url, options = {}) => {
    const requestedUrl = String(url);
    requests.push(requestedUrl);
    if (requestedUrl.includes('/graphql/')) {
      const body = JSON.parse(options.body);
      if (body.query.includes('obtainKrakenToken')) {
        return json({ data: { obtainKrakenToken: { token: 'jwt' } } });
      }
      if (body.query.includes('HomeMiniDevices')) {
        return json({ data: { account: { electricityAgreements: [{
          meterPoint: { mpan: '123', meters: [{
            serialNumber: 'ELEC1', smartDevices: [{ deviceId: '00-11-22-33-44-55-66-77' }]
          }] }
        }], gasAgreements: [] } } });
      }
      return json({ data: { electricity: [{ readAt, consumptionDelta: 500 }] } });
    }
    return json({ results: [], next: null });
  };

  const result = await octopusAdapter.fetch({
    apiKey: 'sk',
    accountNumber: 'A-TEST123',
    mpan: '123',
    serial: 'ELEC1'
  }, {
    fromIso: new Date(Date.now() - 60 * 60 * 1000).toISOString(),
    toIso: new Date(Date.now() + 60 * 60 * 1000).toISOString(),
    homeMiniFromIso: new Date(Date.now() - 60 * 60 * 1000).toISOString()
  });

  assert.equal(result.homeMini.electricity.intervals[0].kwh, 0.5);
  assert.equal(requests.filter((url) => url.includes('/graphql/')).length, 3);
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

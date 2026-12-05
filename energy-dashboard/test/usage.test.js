import test from 'node:test';
import assert from 'node:assert/strict';

import { onRequestGet } from '../functions/api/usage.js';
import { encryptJson } from '../src/lib/crypto.js';

const CREDS_KEY = 'test-provider-credentials-key';
const json = (body) =>
  new Response(JSON.stringify(body), { headers: { 'Content-Type': 'application/json' } });

function ukDate(date) {
  const parts = new Intl.DateTimeFormat('en-GB', {
    timeZone: 'Europe/London',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit'
  }).formatToParts(date);
  const get = (type) => parts.find((part) => part.type === type)?.value;
  return `${get('year')}-${get('month')}-${get('day')}`;
}

function ukMidnightIso(dateString) {
  const [year, month, day] = dateString.split('-').map(Number);
  const target = Date.UTC(year, month - 1, day);
  let instant = target;
  const formatter = new Intl.DateTimeFormat('en-GB', {
    timeZone: 'Europe/London',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
    second: '2-digit',
    hourCycle: 'h23'
  });
  for (let attempt = 0; attempt < 3; attempt += 1) {
    const parts = Object.fromEntries(formatter.formatToParts(new Date(instant))
      .filter((part) => part.type !== 'literal')
      .map((part) => [part.type, Number(part.value)]));
    const represented = Date.UTC(parts.year, parts.month - 1, parts.day, parts.hour, parts.minute, parts.second);
    instant += target - represented;
  }
  return new Date(instant).toISOString();
}

async function callUsage(from, to, { withBattery = false } = {}) {
  const requests = [];
  const providers = {
    energy: {
      adapter: 'octopus',
      config: { accountNumber: 'A-TEST123', mpan: '123', serial: 'ELEC1' },
      creds: await encryptJson(CREDS_KEY, { apiKey: 'sk_test' })
    }
  };
  if (withBattery) {
    providers.battery = {
      adapter: 'hanchu',
      config: { account: 'test@example.com', sn: 'SN1' },
      creds: await encryptJson(CREDS_KEY, { password: 'test-password' })
    };
  }
  const project = {
    id: 'project-1',
    customer_name: 'Test',
    settings: {},
    providers
  };

  globalThis.fetch = async (url, options = {}) => {
    const requestedUrl = String(url);
    requests.push({ url: requestedUrl, options });
    if (requestedUrl.includes('/rest/v1/energy_projects?token=')) return json([project]);
    if (requestedUrl.includes('/rest/v1/energy_projects?id=')) return new Response(null, { status: 204 });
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
      return json({ data: { electricity: [{
        readAt: new Date(Date.now() - 60_000).toISOString(),
        consumptionDelta: 600
      }] } });
    }
    if (requestedUrl.includes('/electricity-meter-points/')) {
      return json({ results: [], next: null });
    }
    throw new Error(`Unexpected test request: ${requestedUrl}`);
  };

  const response = await onRequestGet({
    request: new Request(`https://dashboard.test/api/usage?from=${encodeURIComponent(from)}&to=${encodeURIComponent(to)}`, {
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

test('usage route requests Home Mini telemetry for ranges that include the current UK day', async () => {
  const today = ukDate(new Date());
  const tomorrow = new Date(`${today}T00:00:00Z`);
  tomorrow.setUTCDate(tomorrow.getUTCDate() + 1);
  const from = ukMidnightIso(today);
  const to = ukMidnightIso(ukDate(tomorrow));

  const { response, requests } = await callUsage(from, to);
  const payload = await response.json();
  const graphqlRequests = requests.filter(({ url }) => url.includes('/graphql/'));

  assert.equal(response.status, 200);
  assert.equal(payload.apiVersion, '0.1.3');
  assert.equal(graphqlRequests.length, 3);
  assert.equal(JSON.parse(graphqlRequests[2].options.body).variables.start, from);
  assert.equal(payload.data.energy.homeMini.electricity.intervals[0].kwh, 0.6);
  assert.equal(payload.data.energy.homeMini.gas.intervals.length, 0);
});

test('usage route does not request Home Mini telemetry for a historical-only range', async () => {
  const today = ukDate(new Date());
  const todayMidnight = new Date(`${today}T00:00:00Z`);
  const yesterday = new Date(todayMidnight);
  yesterday.setUTCDate(yesterday.getUTCDate() - 1);

  const { response, requests } = await callUsage(
    ukMidnightIso(ukDate(yesterday)),
    ukMidnightIso(today)
  );
  const payload = await response.json();

  assert.equal(response.status, 200);
  assert.equal(requests.some(({ url }) => url.includes('/graphql/')), false);
  assert.equal(payload.data.energy.homeMini, undefined);
});

test('usage route skips live Hanchu data for a historical-only range', async () => {
  const today = ukDate(new Date());
  const todayMidnight = new Date(`${today}T00:00:00Z`);
  const yesterday = new Date(todayMidnight);
  yesterday.setUTCDate(yesterday.getUTCDate() - 1);
  const { response, requests } = await callUsage(
    ukMidnightIso(ukDate(yesterday)),
    ukMidnightIso(today),
    { withBattery: true }
  );
  const payload = await response.json();

  assert.equal(response.status, 200);
  assert.equal(payload.data.battery, undefined);
  assert.equal(requests.some(({ url }) => url.includes('hanchuess.com')), false);
});

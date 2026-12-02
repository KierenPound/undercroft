import test from 'node:test';
import assert from 'node:assert/strict';

import { decryptJson, encryptJson } from '../src/lib/crypto.js';
import { encodeProviders } from '../src/lib/providers.js';

const CREDS_KEY = 'test-provider-credentials-key';

test('provider updates preserve credentials omitted from the update', async () => {
  const existing = {
    energy: {
      adapter: 'octopus',
      creds: await encryptJson(CREDS_KEY, {
        apiKey: 'secret-api-key',
        mpan: 'old-mpan',
        serial: 'meter-serial'
      })
    }
  };

  const updated = await encodeProviders(CREDS_KEY, {
    energy: { creds: { mpan: 'new-mpan' } }
  }, existing);

  assert.equal(updated.energy.adapter, 'octopus');
  assert.deepEqual(await decryptJson(CREDS_KEY, updated.energy.creds), {
    apiKey: 'secret-api-key',
    mpan: 'new-mpan',
    serial: 'meter-serial'
  });
});

test('new provider credentials are encrypted without changing other providers', async () => {
  const existing = {
    ev: { adapter: 'myenergi', creds: await encryptJson(CREDS_KEY, { hub: '1234' }) }
  };
  const updated = await encodeProviders(CREDS_KEY, {
    battery: { adapter: 'hanchu', creds: { account: 'customer@example.com', password: 'secret' } }
  }, existing);

  assert.deepEqual(await decryptJson(CREDS_KEY, updated.battery.creds), {
    account: 'customer@example.com',
    password: 'secret'
  });
  assert.deepEqual(await decryptJson(CREDS_KEY, updated.ev.creds), { hub: '1234' });
});

import test from 'node:test';
import assert from 'node:assert/strict';

import { decryptJson, encryptJson } from '../src/lib/crypto.js';
import { encodeProviders } from '../src/lib/providers.js';

const CREDS_KEY = 'test-provider-credentials-key';

test('Octopus account number is project config while its API key stays encrypted', async () => {
  const updated = await encodeProviders(CREDS_KEY, {
    energy: {
      adapter: 'octopus',
      config: { accountNumber: 'A-TEST123' },
      creds: { apiKey: 'secret-api-key' }
    }
  });

  assert.deepEqual(updated.energy.config, { accountNumber: 'A-TEST123' });
  assert.deepEqual(await decryptJson(CREDS_KEY, updated.energy.creds), {
    apiKey: 'secret-api-key'
  });
});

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
  // Non-secret config keys are migrated out of the encrypted blob into config.
  assert.deepEqual(await decryptJson(CREDS_KEY, updated.energy.creds), {
    apiKey: 'secret-api-key'
  });
  assert.deepEqual(updated.energy.config, {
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

  // Non-secret `account` moves to config; only the password stays encrypted.
  assert.deepEqual(await decryptJson(CREDS_KEY, updated.battery.creds), {
    password: 'secret'
  });
  assert.deepEqual(updated.battery.config, { account: 'customer@example.com' });
  // The ev provider was not part of this update, so it is left untouched.
  assert.deepEqual(await decryptJson(CREDS_KEY, updated.ev.creds), { hub: '1234' });
});

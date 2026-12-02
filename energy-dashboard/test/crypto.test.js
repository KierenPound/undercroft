import test from 'node:test';
import assert from 'node:assert/strict';

import { toBase64, fromBase64, toBase64Url } from '../src/lib/encoding.js';
import { encryptJson, decryptJson } from '../src/lib/crypto.js';
import { newToken } from '../src/lib/token.js';

test('base64 round-trips arbitrary bytes', () => {
  const bytes = new Uint8Array([0, 1, 2, 250, 255, 128, 64]);
  assert.deepEqual(Array.from(fromBase64(toBase64(bytes))), Array.from(bytes));
});

test('toBase64Url strips padding and uses URL-safe characters', () => {
  const encoded = toBase64Url(new Uint8Array([251, 255, 62, 63]));
  assert.doesNotMatch(encoded, /[+/=]/);
});

test('encrypt/decrypt round-trips a credentials object', async () => {
  const creds = { apiKey: 'sk_live_123', mpan: '1900012345678', nested: { a: 1 } };
  const blob = await encryptJson('a-long-passphrase', creds);

  assert.equal(blob.v, 1);
  assert.equal(typeof blob.iv, 'string');
  assert.ok(blob.ct.length > 0);
  assert.deepEqual(await decryptJson('a-long-passphrase', blob), creds);
});

test('decrypt rejects the wrong passphrase', async () => {
  const blob = await encryptJson('right', { a: 1 });
  await assert.rejects(() => decryptJson('wrong', blob));
});

test('decrypt rejects a malformed blob', async () => {
  await assert.rejects(() => decryptJson('k', { v: 1 }), /Malformed/);
});

test('tokens are unique, URL-safe and 32 chars', () => {
  const a = newToken();
  const b = newToken();
  assert.notEqual(a, b);
  assert.match(a, /^[A-Za-z0-9_-]{32}$/);
});

test('tokens refuse insufficient entropy', () => {
  assert.throws(() => newToken(8), /128 bits/);
});

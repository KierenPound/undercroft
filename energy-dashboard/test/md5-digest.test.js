import test from 'node:test';
import assert from 'node:assert/strict';

import { md5Hex } from '../src/lib/md5.js';
import { digestAuthHeader, parseChallenge } from '../src/lib/digest.js';

test('md5 matches the RFC 1321 test vectors', () => {
  assert.equal(md5Hex(''), 'd41d8cd98f00b204e9800998ecf8427e');
  assert.equal(md5Hex('a'), '0cc175b9c0f1b6a831c399e269772661');
  assert.equal(md5Hex('abc'), '900150983cd24fb0d6963f7d28e17f72');
  assert.equal(md5Hex('message digest'), 'f96b697d7cb7938d525a2f31aaf161d0');
  assert.equal(
    md5Hex('The quick brown fox jumps over the lazy dog'),
    '9e107d9d372bb6826bd81d3542a419d6'
  );
});

test('digestAuthHeader reproduces the RFC 2617 example response', () => {
  const header = digestAuthHeader({
    username: 'Mufasa',
    password: 'Circle Of Life',
    method: 'GET',
    uri: '/dir/index.html',
    challenge: {
      realm: 'testrealm@host.com',
      nonce: 'dcd98b7102dd2f0e8b11d0f600bfb0c093',
      qop: 'auth',
      opaque: '5ccc069c403ebaf9f0171e9517f40e41'
    },
    cnonce: '0a4f113b',
    nc: '00000001'
  });

  assert.match(header, /response="6629fae49393a05397450978507c4ef1"/);
  assert.match(header, /qop=auth/);
  assert.match(header, /opaque="5ccc069c403ebaf9f0171e9517f40e41"/);
});

test('parseChallenge handles quoted and bare parameters', () => {
  const parsed = parseChallenge(
    'Digest realm="myenergi", nonce="abc123", qop="auth", algorithm=MD5'
  );
  assert.equal(parsed.realm, 'myenergi');
  assert.equal(parsed.nonce, 'abc123');
  assert.equal(parsed.qop, 'auth');
  assert.equal(parsed.algorithm, 'MD5');
});

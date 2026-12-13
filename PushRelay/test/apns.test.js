'use strict';
const test = require('node:test');
const assert = require('node:assert');
const crypto = require('node:crypto');
const { makeJwt } = require('../apns');

test('APNs JWT is ES256, verifiable with the key', () => {
  const { privateKey, publicKey } = crypto.generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
  const pem = privateKey.export({ type: 'pkcs8', format: 'pem' });
  const jwt = makeJwt({ keyId: 'ABC123DEFG', teamId: 'XFXK72ST27', privateKey: pem }, 1700000000);
  const [h, c, s] = jwt.split('.');
  const header = JSON.parse(Buffer.from(h, 'base64url').toString());
  const claims = JSON.parse(Buffer.from(c, 'base64url').toString());
  assert.deepStrictEqual(header, { alg: 'ES256', kid: 'ABC123DEFG' });
  assert.deepStrictEqual(claims, { iss: 'XFXK72ST27', iat: 1700000000 });
  const ok = crypto.verify('sha256', Buffer.from(`${h}.${c}`), { key: publicKey, dsaEncoding: 'ieee-p1363' }, Buffer.from(s, 'base64url'));
  assert.ok(ok);
});

'use strict';
const test = require('node:test');
const assert = require('node:assert');
const crypto = require('node:crypto');
const { verifyAppleIdentityToken } = require('../appleid');

function sign(claims, privateKey, kid = 'k1') {
  const h = Buffer.from(JSON.stringify({ alg: 'RS256', kid })).toString('base64url');
  const c = Buffer.from(JSON.stringify(claims)).toString('base64url');
  const s = crypto.sign('RSA-SHA256', Buffer.from(`${h}.${c}`), privateKey).toString('base64url');
  return `${h}.${c}.${s}`;
}

test('Apple identity token: valid, wrong audience, expired, forged', async () => {
  const { privateKey, publicKey } = crypto.generateKeyPairSync('rsa', { modulusLength: 2048 });
  const keys = [{ ...publicKey.export({ format: 'jwk' }), kid: 'k1', alg: 'RS256' }];
  const aud = new Set(['aysersHobbies.ProjectJade']);
  const exp = Math.floor(Date.now() / 1000) + 600;
  const base = { iss: 'https://appleid.apple.com', aud: 'aysersHobbies.ProjectJade', sub: 'user.123', exp };
  assert.strictEqual(await verifyAppleIdentityToken(sign(base, privateKey), aud, { keys }), 'user.123');
  assert.strictEqual(await verifyAppleIdentityToken(sign({ ...base, aud: 'other.app' }, privateKey), aud, { keys }), null);
  assert.strictEqual(await verifyAppleIdentityToken(sign({ ...base, exp: 1 }, privateKey), aud, { keys }), null);
  const other = crypto.generateKeyPairSync('rsa', { modulusLength: 2048 }).privateKey;
  assert.strictEqual(await verifyAppleIdentityToken(sign(base, other), aud, { keys }), null);
});

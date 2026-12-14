'use strict';
// Verifies a Sign in with Apple identity token (RS256 JWT signed by Apple) and returns its user id.

const crypto = require('node:crypto');

const APPLE_ISSUER = 'https://appleid.apple.com';
const KEYS_URL = 'https://appleid.apple.com/auth/keys';
let cachedKeys = null;
let cachedAt = 0;

async function appleKeys(fetchImpl = fetch) {
  if (cachedKeys && Date.now() - cachedAt < 6 * 3600 * 1000) return cachedKeys;
  const r = await fetchImpl(KEYS_URL);
  if (!r.ok) throw new Error('apple keys unavailable');
  cachedKeys = (await r.json()).keys || [];
  cachedAt = Date.now();
  return cachedKeys;
}

/// Returns the Apple user id (`sub`) if the token is valid for one of `audiences`, else null.
async function verifyAppleIdentityToken(token, audiences, { keys, now = Date.now() } = {}) {
  const parts = String(token || '').split('.');
  if (parts.length !== 3) return null;
  let header, claims;
  try {
    header = JSON.parse(Buffer.from(parts[0], 'base64url').toString());
    claims = JSON.parse(Buffer.from(parts[1], 'base64url').toString());
  } catch {
    return null;
  }
  if (header.alg !== 'RS256') return null;
  const jwk = (keys || (await appleKeys())).find((k) => k.kid === header.kid);
  if (!jwk) return null;
  const ok = crypto.verify(
    'RSA-SHA256',
    Buffer.from(`${parts[0]}.${parts[1]}`),
    crypto.createPublicKey({ key: jwk, format: 'jwk' }),
    Buffer.from(parts[2], 'base64url'),
  );
  if (!ok) return null;
  if (claims.iss !== APPLE_ISSUER) return null;
  if (!audiences.has(claims.aud)) return null;
  if (typeof claims.exp !== 'number' || claims.exp * 1000 < now) return null;
  return typeof claims.sub === 'string' ? claims.sub : null;
}

module.exports = { verifyAppleIdentityToken };

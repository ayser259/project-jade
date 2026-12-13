'use strict';
// Minimal APNs client: token (.p8) auth over HTTP/2.

const http2 = require('node:http2');
const crypto = require('node:crypto');

const HOSTS = {
  production: 'https://api.push.apple.com',
  sandbox: 'https://api.sandbox.push.apple.com',
};

function base64url(input) {
  return Buffer.from(input).toString('base64').replace(/=+$/, '').replace(/\+/g, '-').replace(/\//g, '_');
}

function makeJwt({ keyId, teamId, privateKey }, nowSeconds) {
  const header = base64url(JSON.stringify({ alg: 'ES256', kid: keyId }));
  const claims = base64url(JSON.stringify({ iss: teamId, iat: nowSeconds }));
  const signature = crypto.sign('sha256', Buffer.from(`${header}.${claims}`), {
    key: privateKey,
    dsaEncoding: 'ieee-p1363',
  });
  return `${header}.${claims}.${base64url(signature)}`;
}

function createApnsClient(config) {
  const sessions = {};
  let cachedJwt = null;
  let jwtIssuedAt = 0;

  function jwt() {
    const now = Math.floor(Date.now() / 1000);
    // Apple wants a token refreshed between 20 and 60 minutes.
    if (!cachedJwt || now - jwtIssuedAt > 45 * 60) {
      cachedJwt = makeJwt(config, now);
      jwtIssuedAt = now;
    }
    return cachedJwt;
  }

  function session(environment) {
    const existing = sessions[environment];
    if (existing && !existing.closed && !existing.destroyed) return existing;
    const s = http2.connect(HOSTS[environment]);
    s.on('error', () => s.destroy());
    s.on('goaway', () => s.close());
    sessions[environment] = s;
    return s;
  }

  function sendBackground({ deviceToken, bundleId, environment, payload }) {
    return new Promise((resolve) => {
      if (!config.privateKey || !config.keyId || !config.teamId) {
        resolve({ status: 0, reason: 'APNs not configured' });
        return;
      }
      const req = session(environment).request({
        ':method': 'POST',
        ':path': `/3/device/${deviceToken}`,
        authorization: `bearer ${jwt()}`,
        'apns-topic': bundleId,
        'apns-push-type': 'background',
        'apns-priority': '5',
        'apns-collapse-id': 'mail',
        'apns-expiration': String(Math.floor(Date.now() / 1000) + 3600),
      });
      let status = 0;
      let body = '';
      req.setEncoding('utf8');
      req.on('response', (headers) => { status = headers[':status']; });
      req.on('data', (chunk) => { body += chunk; });
      req.on('end', () => {
        let reason;
        try { reason = body ? JSON.parse(body).reason : undefined; } catch { /* ignore */ }
        resolve({ status, reason });
      });
      req.on('error', (err) => resolve({ status: 0, reason: err.message }));
      req.setTimeout(10000, () => { req.close(); resolve({ status: 0, reason: 'timeout' }); });
      req.end(JSON.stringify(payload));
    });
  }

  return { sendBackground };
}

module.exports = { createApnsClient, makeJwt };

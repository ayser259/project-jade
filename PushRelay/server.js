'use strict';
// Project Jade push relay.
//
//   Gmail users.watch -> Pub/Sub topic -> push subscription -> POST /pubsub (this service)
//   -> background push via APNs to every device registered for that mailbox.
//
// Stores only: APNs device token, platform, bundle id, APNs environment, and the Gmail
// addresses that device asked for. Pub/Sub messages carry only {emailAddress, historyId}.
// Devices fetch mail themselves with their own Gmail sign-in.

const http = require('node:http');
const crypto = require('node:crypto');
const { Firestore } = require('@google-cloud/firestore');
const { OAuth2Client } = require('google-auth-library');
const { createApnsClient } = require('./apns');
const { verifyAppleIdentityToken } = require('./appleid');

const PORT = Number(process.env.PORT || 8080);
const PUBSUB_AUDIENCE = process.env.PUBSUB_AUDIENCE || '';          // relay URL + /pubsub
const PUBSUB_SERVICE_ACCOUNT = process.env.PUBSUB_SERVICE_ACCOUNT || ''; // invoker SA email
const ALLOWED_BUNDLES = new Set((process.env.ALLOWED_BUNDLE_IDS || 'aysersHobbies.ProjectJade,aysersHobbies.ProjectJadeMac').split(','));
const MIN_PUSH_INTERVAL_MS = Number(process.env.MIN_PUSH_INTERVAL_MS || 20000);

const db = new Firestore();
const devices = db.collection('devices');
const authClient = new OAuth2Client();
const apns = createApnsClient({
  keyId: process.env.APNS_KEY_ID,
  teamId: process.env.APNS_TEAM_ID,
  privateKey: process.env.APNS_PRIVATE_KEY,
});

const lastPushByDevice = new Map();

function send(res, status, body) {
  res.writeHead(status, { 'content-type': 'application/json' });
  res.end(JSON.stringify(body ?? {}));
}

function readJson(req, limit = 64 * 1024) {
  return new Promise((resolve, reject) => {
    let size = 0;
    const chunks = [];
    req.on('data', (c) => {
      size += c.length;
      if (size > limit) { reject(new Error('too large')); req.destroy(); return; }
      chunks.push(c);
    });
    req.on('end', () => {
      try { resolve(JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}')); } catch (e) { reject(e); }
    });
    req.on('error', reject);
  });
}

const deviceId = (token) => crypto.createHash('sha256').update(token).digest('hex');

/// The caller proves it owns the mailbox by passing that account's Gmail access token;
/// we ask Gmail whose mailbox it is. The token is used once and never stored.
async function verifiedMailbox(accessToken) {
  const r = await fetch('https://gmail.googleapis.com/gmail/v1/users/me/profile', {
    headers: { authorization: `Bearer ${accessToken}` },
  });
  if (!r.ok) return null;
  const profile = await r.json();
  return typeof profile.emailAddress === 'string' ? profile.emailAddress.toLowerCase() : null;
}

async function handleRegister(req, res) {
  const auth = req.headers.authorization || '';
  const accessToken = auth.startsWith('Bearer ') ? auth.slice(7) : '';
  if (!accessToken) return send(res, 401, { error: 'missing token' });
  const body = await readJson(req);
  const { deviceToken, platform, bundleId, environment } = body;
  const email = String(body.email || '').toLowerCase();
  if (!/^[0-9a-f]{64,200}$/i.test(deviceToken || '')) return send(res, 400, { error: 'bad device token' });
  if (!ALLOWED_BUNDLES.has(bundleId)) return send(res, 400, { error: 'bad bundle id' });
  if (!['ios', 'macos'].includes(platform)) return send(res, 400, { error: 'bad platform' });
  if (!['sandbox', 'production'].includes(environment)) return send(res, 400, { error: 'bad environment' });

  const owner = await verifiedMailbox(accessToken);
  if (!owner || owner !== email) return send(res, 403, { error: 'mailbox not verified' });
  // Optional: Sign in with Apple links this device to the user's Apple ID.
  const appleUserId = body.appleIdentityToken
    ? await verifyAppleIdentityToken(body.appleIdentityToken, ALLOWED_BUNDLES).catch(() => null)
    : null;

  const ref = devices.doc(deviceId(deviceToken));
  await db.runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    const emails = new Set(snap.exists ? snap.get('emails') || [] : []);
    emails.add(email);
    const appleUser = appleUserId || (snap.exists ? snap.get('appleUserId') || null : null);
    tx.set(ref, {
      deviceToken, platform, bundleId, environment,
      emails: [...emails],
      appleUserId: appleUser,
      updatedAt: Firestore.FieldValue.serverTimestamp(),
    });
  });
  return send(res, 200, { ok: true });
}

async function handleUnregister(req, res) {
  const body = await readJson(req);
  const { deviceToken } = body;
  const email = String(body.email || '').toLowerCase();
  const auth = req.headers.authorization || '';
  const owner = auth.startsWith('Bearer ') ? await verifiedMailbox(auth.slice(7)) : null;
  if (!deviceToken || !owner || owner !== email) return send(res, 403, { error: 'not verified' });
  const ref = devices.doc(deviceId(deviceToken));
  await ref.set({ emails: Firestore.FieldValue.arrayRemove(email) }, { merge: true });
  return send(res, 200, { ok: true });
}

async function verifyPubSub(req) {
  const auth = req.headers.authorization || '';
  if (!auth.startsWith('Bearer ')) return false;
  try {
    const ticket = await authClient.verifyIdToken({ idToken: auth.slice(7), audience: PUBSUB_AUDIENCE });
    const p = ticket.getPayload();
    return p.email_verified && (!PUBSUB_SERVICE_ACCOUNT || p.email === PUBSUB_SERVICE_ACCOUNT);
  } catch {
    return false;
  }
}

async function handlePubSub(req, res) {
  if (!(await verifyPubSub(req))) return send(res, 403, { error: 'unauthenticated' });
  const envelope = await readJson(req);
  let data;
  try {
    data = JSON.parse(Buffer.from(envelope?.message?.data || '', 'base64').toString('utf8'));
  } catch {
    return send(res, 204); // malformed: ack so Pub/Sub doesn't retry forever
  }
  const email = String(data.emailAddress || '').toLowerCase();
  if (!email) return send(res, 204);

  const snap = await devices.where('emails', 'array-contains', email).get();
  const now = Date.now();
  await Promise.all(snap.docs.map(async (doc) => {
    const d = doc.data();
    // Gmail fires for every inbox change (new mail, reads, labels); coalesce bursts per device.
    if (now - (lastPushByDevice.get(doc.id) || 0) < MIN_PUSH_INTERVAL_MS) return;
    lastPushByDevice.set(doc.id, now);
    const result = await apns.sendBackground({
      deviceToken: d.deviceToken,
      bundleId: d.bundleId,
      environment: d.environment,
      payload: { aps: { 'content-available': 1 }, account: email, historyId: String(data.historyId || '') },
    });
    if (result.status === 410 || result.reason === 'BadDeviceToken' || result.reason === 'Unregistered') {
      await doc.ref.delete();
    } else if (result.status !== 200) {
      console.warn(`apns ${result.status} ${result.reason || ''} for ${doc.id.slice(0, 8)}`);
    }
  }));
  return send(res, 204);
}

const server = http.createServer(async (req, res) => {
  try {
    const url = new URL(req.url, 'http://x');
    if (req.method === 'GET' && url.pathname === '/healthz') return send(res, 200, { ok: true });
    if (req.method === 'POST' && url.pathname === '/register') return await handleRegister(req, res);
    if (req.method === 'POST' && url.pathname === '/unregister') return await handleUnregister(req, res);
    if (req.method === 'POST' && url.pathname === '/pubsub') return await handlePubSub(req, res);
    return send(res, 404, { error: 'not found' });
  } catch (err) {
    console.error(err);
    return send(res, 500, { error: 'internal' });
  }
});

if (require.main === module) {
  server.listen(PORT, () => console.log(`jade push relay on :${PORT}`));
}

module.exports = { server, deviceId };

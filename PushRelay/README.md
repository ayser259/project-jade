# Jade push relay

Gmail `users.watch` → Pub/Sub topic `gmail-push` → push subscription → this Cloud Run service →
silent APNs push to each device registered for that mailbox → the app refreshes with its own sign-in.

- Stores only APNs device tokens, platform, bundle id, APNs environment and Gmail addresses (Firestore `devices`).
- Pub/Sub messages carry only `{emailAddress, historyId}`. No mail content or Gmail credentials reach the relay.
- `/register` optionally takes a Sign in with Apple identity token (verified against Apple's keys) and stores the Apple user id on the device.
- `/register` proves mailbox ownership by asking Gmail for the profile behind the caller's access token (not stored).
- `/pubsub` accepts only Google-signed OIDC tokens from the `jade-pubsub-invoker` service account.
- Bursts (Gmail notifies on every inbox change) are coalesced to one push per device per 20 s.
- The apps renew each account's Gmail watch (7-day lifetime) on refresh.

Setup: `./PushRelay/deploy.sh <PROJECT_ID> <APNS_KEY_ID> <path/to/AuthKey.p8>` (writes `PushRelayConfig.swift`).
Tests: `cd PushRelay && npm test`.

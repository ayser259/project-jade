#!/usr/bin/env bash
# One-command setup for the Project Jade push relay. Safe to run again.
#   ./PushRelay/deploy.sh <PROJECT_ID> <APNS_KEY_ID> <path/to/AuthKey.p8> [region]
set -euo pipefail

PROJECT_ID="${1:?project id}"
KEY_ID="${2:?APNs key id}"
P8="${3:?path to .p8}"
REGION="${4:-us-west1}"
TEAM_ID="XFXK72ST27"
SERVICE="jade-push-relay"
TOPIC="gmail-push"
SUB="gmail-push-relay"
RUNTIME_SA="jade-relay@${PROJECT_ID}.iam.gserviceaccount.com"
INVOKER_SA="jade-pubsub-invoker@${PROJECT_ID}.iam.gserviceaccount.com"
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"

[ -f "$P8" ] || { echo "Can't find $P8"; exit 1; }
step() { printf '\n==> %s\n' "$*"; }
quiet() { "$@" >/dev/null 2>&1 || true; }

gcloud config set project "$PROJECT_ID" >/dev/null
PROJECT_NUMBER="$(gcloud projects describe "$PROJECT_ID" --format='value(projectNumber)')"

step "Turning on Pub/Sub, Cloud Run, Firestore, Secret Manager, Cloud Build"
gcloud services enable pubsub.googleapis.com run.googleapis.com firestore.googleapis.com \
  secretmanager.googleapis.com cloudbuild.googleapis.com artifactregistry.googleapis.com gmail.googleapis.com

step "Firestore database (device list)"
gcloud firestore databases describe --database='(default)' >/dev/null 2>&1 || \
  gcloud firestore databases create --location="$REGION" --type=firestore-native

step "Gmail topic"
quiet gcloud pubsub topics create "$TOPIC"
gcloud pubsub topics add-iam-policy-binding "$TOPIC" \
  --member=serviceAccount:gmail-api-push@system.gserviceaccount.com --role=roles/pubsub.publisher >/dev/null

step "APNs key -> Secret Manager"
if gcloud secrets describe apns-key >/dev/null 2>&1; then
  # Only add a new version when the key file changed.
  current="$(gcloud secrets versions access latest --secret=apns-key 2>/dev/null || true)"
  [ "$current" = "$(cat "$P8")" ] || gcloud secrets versions add apns-key --data-file="$P8" >/dev/null
else
  gcloud secrets create apns-key --data-file="$P8" --replication-policy=automatic >/dev/null
fi

step "Service accounts"
quiet gcloud iam service-accounts create jade-relay --display-name="Jade push relay"
quiet gcloud iam service-accounts create jade-pubsub-invoker --display-name="Jade Pub/Sub push"
# New service accounts take a little while to be usable in IAM bindings.
for sa in "$RUNTIME_SA" "$INVOKER_SA"; do
  for _ in $(seq 1 30); do
    gcloud iam service-accounts describe "$sa" >/dev/null 2>&1 && break
    sleep 5
  done
done
retry() { for i in 1 2 3 4 5 6; do "$@" && return 0; echo "  (waiting for IAM to catch up, retry $i)"; sleep 15; done; "$@"; }
retry gcloud projects add-iam-policy-binding "$PROJECT_ID" --member="serviceAccount:$RUNTIME_SA" --role=roles/datastore.user --condition=None >/dev/null
retry gcloud secrets add-iam-policy-binding apns-key --member="serviceAccount:$RUNTIME_SA" --role=roles/secretmanager.secretAccessor >/dev/null
# Lets Pub/Sub mint the identity token it attaches to each push.
retry gcloud projects add-iam-policy-binding "$PROJECT_ID" \
  --member="serviceAccount:service-${PROJECT_NUMBER}@gcp-sa-pubsub.iam.gserviceaccount.com" \
  --role=roles/iam.serviceAccountTokenCreator --condition=None >/dev/null

step "Deploying the relay (a few minutes the first time)"
gcloud run deploy "$SERVICE" --source "$HERE" --region "$REGION" \
  --service-account "$RUNTIME_SA" --allow-unauthenticated \
  --min-instances 0 --max-instances 2 --memory 256Mi \
  --set-secrets APNS_PRIVATE_KEY=apns-key:latest \
  --set-env-vars "APNS_KEY_ID=${KEY_ID},APNS_TEAM_ID=${TEAM_ID},PUBSUB_SERVICE_ACCOUNT=${INVOKER_SA}" --quiet
URL="$(gcloud run services describe "$SERVICE" --region "$REGION" --format='value(status.url)')"
gcloud run services update "$SERVICE" --region "$REGION" --update-env-vars "PUBSUB_AUDIENCE=${URL}/pubsub" --quiet >/dev/null

step "Pub/Sub -> relay subscription"
if gcloud pubsub subscriptions describe "$SUB" >/dev/null 2>&1; then
  gcloud pubsub subscriptions update "$SUB" --push-endpoint="${URL}/pubsub" \
    --push-auth-service-account="$INVOKER_SA" --push-auth-token-audience="${URL}/pubsub" >/dev/null
else
  gcloud pubsub subscriptions create "$SUB" --topic="$TOPIC" --push-endpoint="${URL}/pubsub" \
    --push-auth-service-account="$INVOKER_SA" --push-auth-token-audience="${URL}/pubsub" \
    --ack-deadline=20 --message-retention-duration=1h >/dev/null
fi

step "Pointing the apps at the relay"
cat > "$REPO/Packages/ProjectJadeShared/Sources/ProjectJadeShared/PushRelayConfig.swift" <<SWIFT
// Written by PushRelay/deploy.sh. Re-run it to change.
enum PushRelayConfig {
    static let relayURL = "${URL}"
    static let gmailTopic = "projects/${PROJECT_ID}/topics/${TOPIC}"
}
SWIFT

curl -fsS "${URL}/health" >/dev/null && echo "Relay is up." || true
printf '\nDone. Relay: %s\nRebuild the apps in Xcode; each device registers itself on its next refresh.\n' "$URL"

#!/usr/bin/env bash
# Deletes what deploy.sh and client-vm.sh created so nothing keeps billing.
# Keeps the bucket, the Pub/Sub topic/subscription and the service account (shared with HW4).
#
# Usage: ./teardown.sh            (asks before deleting)
#        ./teardown.sh --yes      (no prompt)
#        ./teardown.sh --yes --images   (also delete the Artifact Registry repository)

set -uo pipefail
cd "$(dirname "$0")"
source ./config.sh

if [[ "${1:-}" != "--yes" ]]; then
  read -r -p "Delete cluster $CLUSTER, VMs $LOGGER_VM and $CLIENT_VM? [y/N] " ans
  [[ "$ans" =~ ^[Yy]$ ]] || exit 0
fi

gcloud config set project "$PROJECT_ID" --quiet >/dev/null 2>&1

# Delete the LoadBalancer service first so GKE removes the forwarding rule and firewall rules
if gcloud container clusters describe "$CLUSTER" --zone="$ZONE" >/dev/null 2>&1; then
  gcloud container clusters get-credentials "$CLUSTER" --zone="$ZONE" >/dev/null 2>&1 \
    && kubectl delete service "$DEPLOYMENT" --namespace="$K8S_NAMESPACE" --ignore-not-found --wait=true
  gcloud container clusters delete "$CLUSTER" --zone="$ZONE" --quiet &
fi

for vm in "$LOGGER_VM" "$CLIENT_VM"; do
  gcloud compute instances describe "$vm" --zone="$ZONE" >/dev/null 2>&1 \
    && gcloud compute instances delete "$vm" --zone="$ZONE" --quiet &
done

if [[ " $* " == *" --images "* ]]; then
  gcloud artifacts repositories delete "$AR_REPO" --location="$REGION" --quiet &
fi

wait
echo "Teardown finished."

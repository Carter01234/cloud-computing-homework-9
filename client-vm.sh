#!/usr/bin/env bash
# Runs the provided HTTP client on a VM against the GKE web server.
# Creates the client VM if needed, copies ../linux-http-client onto it, runs it,
# and saves the output to results/client-run.txt.
#
# Usage: ./client-vm.sh [NUM_REQUESTS] [extra client args...]
#   ./client-vm.sh 300
#   ./client-vm.sh 300 --random 42
# The client prints nothing unless --verbose is given, so it is always passed.

set -euo pipefail
cd "$(dirname "$0")"
source ./config.sh

NUM_REQUESTS="${1:-300}"
shift || true
CLIENT_BIN="../linux-http-client"
[[ -f "$CLIENT_BIN" ]] || { echo "ERROR: $CLIENT_BIN not found"; exit 1; }

IP=$(kubectl get service "$DEPLOYMENT" --namespace="$K8S_NAMESPACE" \
  -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
[[ -n "$IP" ]] || { echo "ERROR: web server has no external IP yet - run ./deploy.sh first"; exit 1; }

if ! gcloud compute instances describe "$CLIENT_VM" --zone="$ZONE" >/dev/null 2>&1; then
  echo "==> Creating $CLIENT_VM"
  gcloud compute instances create "$CLIENT_VM" \
    --zone="$ZONE" \
    --machine-type="$CLIENT_MACHINE_TYPE" \
    --image-family=ubuntu-2404-lts-amd64 \
    --image-project=ubuntu-os-cloud \
    --no-service-account --no-scopes
  echo "  waiting for SSH..."
  for _ in {1..20}; do
    gcloud compute ssh "$CLIENT_VM" --zone="$ZONE" --command=true --quiet >/dev/null 2>&1 && break
    sleep 10
  done
fi

echo "==> Copying the HTTP client to $CLIENT_VM"
gcloud compute scp "$CLIENT_BIN" "$CLIENT_VM":~/linux-http-client --zone="$ZONE" --quiet
gcloud compute ssh "$CLIENT_VM" --zone="$ZONE" --quiet --command="chmod +x ~/linux-http-client"

mkdir -p results
CMD="./linux-http-client --domain $IP --port $SERVICE_PORT --num_requests $NUM_REQUESTS -i 9999 --bucket none --webdir none --verbose $* 2>&1"
echo "==> Running on $CLIENT_VM: $CMD"
gcloud compute ssh "$CLIENT_VM" --zone="$ZONE" --quiet --command="$CMD" > results/client-run.txt

# Summary: each response's status line looks like "200 OK" / "404 Not Found"
echo
echo "==> Requests sent: $(grep -c '^Requesting ' results/client-run.txt || true)"
echo "==> Responses by status:"
grep -E '^[0-9]{3} [A-Z]' results/client-run.txt | sort | uniq -c | sort -rn || true
echo
echo "Full output (every request and response) saved to results/client-run.txt"
echo "Delete the VM when done: gcloud compute instances delete $CLIENT_VM --zone=$ZONE --quiet"

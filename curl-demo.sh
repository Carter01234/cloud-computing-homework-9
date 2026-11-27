#!/usr/bin/env bash
# Demonstrates the web server's status codes with curl (take screenshots of this output).
#   200  existing file
#   404  non-existent file            (logged to Cloud Logging as WARNING)
#   501  PUT, DELETE, HEAD, CONNECT, OPTIONS, TRACE, PATCH   (logged as ERROR)
#   403  request from a banned country (logged as CRITICAL, sent to the error-logger VM)
#
# Usage: ./curl-demo.sh [EXTERNAL_IP]   (looks up the LoadBalancer IP if omitted)

set -uo pipefail
cd "$(dirname "$0")"
source ./config.sh

IP="${1:-$(kubectl get service "$DEPLOYMENT" --namespace="$K8S_NAMESPACE" \
  -o jsonpath='{.status.loadBalancer.ingress[0].ip}')}"
[[ -n "$IP" ]] || { echo "ERROR: no external IP; pass it as the first argument"; exit 1; }
URL="http://${IP}:${SERVICE_PORT}"

run() {
  echo
  echo "\$ $*"
  "$@"
  echo
}

echo "########## 200 OK: existing file ##########"
run curl -sS -o /dev/null -D - "$URL/1.html"    # headers only; the page body is long

echo "########## 404 Not Found: non-existent file ##########"
run curl -sS -i "$URL/does-not-exist.html"

echo "########## 501 Not Implemented: other HTTP methods ##########"
for method in PUT DELETE CONNECT OPTIONS TRACE PATCH; do
  run curl -sS -i -X "$method" "$URL/1.html"
done
# HEAD has its own flag: `curl -X HEAD` would wait for a body that never comes
run curl -sS -I "$URL/1.html"

echo "########## 403 Forbidden: banned country (watch the error-logger VM) ##########"
run curl -sS -i -H "X-country: Iran" "$URL/1.html"

echo "########## Cloud Logging entries for 404 / 501 / 403 (may take ~30 s to appear) ##########"
sleep 20
gcloud logging read \
  "resource.type=\"k8s_container\" AND resource.labels.container_name=\"${IMAGE_NAME}\" AND severity>=WARNING" \
  --project="$PROJECT_ID" --freshness=10m --limit=15 \
  --format='table(timestamp, severity, jsonPayload.status, jsonPayload.message)'

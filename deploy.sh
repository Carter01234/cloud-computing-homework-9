#!/usr/bin/env bash
# Creates and starts the Homework 9 deployment:
#   1. Pub/Sub topic + subscription and IAM roles (idempotent, most already exist from HW4)
#   2. Builds the web-server container with Cloud Build and pushes it to Artifact Registry
#   3. Creates a GKE cluster with Workload Identity
#   4. Creates the Kubernetes service account, deployment and LoadBalancer service with
#      kubectl/gcloud commands only (no YAML file is written). The deployment's identity is
#      fixed with sed on the generated manifest instead of a manual editing step.
#   5. Creates the error-logger VM that runs the banned-country monitor (second app)
#
# Usage (from the homework9/ folder):
#   ./deploy.sh
# Safe to re-run: existing resources are kept, and a new image is built and rolled out.

set -euo pipefail
cd "$(dirname "$0")"
source ./config.sh

need() {
  command -v "$1" >/dev/null 2>&1 || { echo "ERROR: '$1' not found. $2"; exit 1; }
}
need gcloud "Install the Google Cloud CLI."
need kubectl "Install with: gcloud components install kubectl"
need gke-gcloud-auth-plugin "Install with: gcloud components install gke-gcloud-auth-plugin"

for f in file-server/Dockerfile file-server/requirements.txt file-server/file-server.py \
         error-logger/error-logger.py error-logger/error-logger-startup.sh; do
  [[ -f "$f" ]] || { echo "ERROR: missing $f"; exit 1; }
done

gcloud config set project "$PROJECT_ID" --quiet >/dev/null 2>&1
PROJECT_NUMBER=$(gcloud projects describe "$PROJECT_ID" --format='value(projectNumber)')
# Default compute service account: used by the GKE nodes and (in newer projects) by Cloud Build
NODE_SA="${PROJECT_NUMBER}-compute@developer.gserviceaccount.com"

step() { echo; echo "==> $*"; }

# ---------------------------------------------------------------------------
step "Enabling APIs"
gcloud services enable container.googleapis.com artifactregistry.googleapis.com \
  cloudbuild.googleapis.com pubsub.googleapis.com logging.googleapis.com \
  storage.googleapis.com compute.googleapis.com

# ---------------------------------------------------------------------------
step "Pub/Sub topic '$TOPIC' and subscription '$SUBSCRIPTION'"
gcloud pubsub topics describe "$TOPIC" >/dev/null 2>&1 \
  || gcloud pubsub topics create "$TOPIC"
gcloud pubsub subscriptions describe "$SUBSCRIPTION" >/dev/null 2>&1 \
  || gcloud pubsub subscriptions create "$SUBSCRIPTION" --topic="$TOPIC"

# ---------------------------------------------------------------------------
step "IAM roles (bindings are idempotent)"
# The web server reads the bucket, publishes forbidden requests and writes logs;
# the error logger subscribes. Both run as $GSA.
gcloud storage buckets add-iam-policy-binding "gs://$BUCKET" \
  --member="serviceAccount:$GSA" --role=roles/storage.objectViewer >/dev/null
for role in roles/pubsub.publisher roles/pubsub.subscriber roles/logging.logWriter; do
  gcloud projects add-iam-policy-binding "$PROJECT_ID" --member="serviceAccount:$GSA" \
    --role="$role" --condition=None --quiet >/dev/null
done
# GKE nodes need to write system/container logs and metrics; Cloud Build needs to build.
for role in roles/container.defaultNodeServiceAccount roles/cloudbuild.builds.builder; do
  gcloud projects add-iam-policy-binding "$PROJECT_ID" --member="serviceAccount:$NODE_SA" \
    --role="$role" --condition=None --quiet >/dev/null
done

# ---------------------------------------------------------------------------
# Start the error-logger VM now (in the background) so it boots while the cluster is built
step "Error-logger VM '$LOGGER_VM' (second app)"
LOGGER_PID=""
if gcloud compute instances describe "$LOGGER_VM" --zone="$ZONE" >/dev/null 2>&1; then
  echo "  $LOGGER_VM already exists - updating its code and restarting it"
  gcloud compute instances add-metadata "$LOGGER_VM" --zone="$ZONE" \
    --metadata-from-file=startup-script=error-logger/error-logger-startup.sh,error-logger-py=error-logger/error-logger.py
  # The startup script runs on every boot, so (re)booting picks up the new code
  if [[ "$(gcloud compute instances describe "$LOGGER_VM" --zone="$ZONE" --format='value(status)')" == "RUNNING" ]]; then
    gcloud compute instances reset "$LOGGER_VM" --zone="$ZONE" > /tmp/hw9-logger-vm.log 2>&1 &
  else
    gcloud compute instances start "$LOGGER_VM" --zone="$ZONE" > /tmp/hw9-logger-vm.log 2>&1 &
  fi
  LOGGER_PID=$!
else
  gcloud compute instances create "$LOGGER_VM" \
    --zone="$ZONE" \
    --machine-type="$LOGGER_MACHINE_TYPE" \
    --service-account="$GSA" \
    --scopes=cloud-platform \
    --metadata-from-file=startup-script=error-logger/error-logger-startup.sh,error-logger-py=error-logger/error-logger.py \
    > /tmp/hw9-logger-vm.log 2>&1 &
  LOGGER_PID=$!
fi

# ---------------------------------------------------------------------------
step "Artifact Registry repository '$AR_REPO'"
gcloud artifacts repositories describe "$AR_REPO" --location="$REGION" >/dev/null 2>&1 \
  || gcloud artifacts repositories create "$AR_REPO" --repository-format=docker \
       --location="$REGION" --description="Homework 9 images"
# Let the GKE nodes pull images from the repository
gcloud artifacts repositories add-iam-policy-binding "$AR_REPO" --location="$REGION" \
  --member="serviceAccount:$NODE_SA" --role=roles/artifactregistry.reader >/dev/null

# ---------------------------------------------------------------------------
IMAGE_TAG=$(date +%Y%m%d-%H%M%S)   # new tag each run so a re-run rolls out the new code
IMAGE="${REGION}-docker.pkg.dev/${PROJECT_ID}/${AR_REPO}/${IMAGE_NAME}:${IMAGE_TAG}"
step "Building container image with Cloud Build: $IMAGE"
gcloud builds submit file-server --tag "$IMAGE" --region="$REGION"

# ---------------------------------------------------------------------------
step "GKE cluster '$CLUSTER'"
if gcloud container clusters describe "$CLUSTER" --zone="$ZONE" >/dev/null 2>&1; then
  echo "  cluster already exists"
else
  gcloud container clusters create "$CLUSTER" \
    --zone="$ZONE" \
    --num-nodes="$NUM_NODES" \
    --machine-type="$NODE_MACHINE_TYPE" \
    --disk-size="$NODE_DISK_SIZE_GB" \
    --workload-pool="${PROJECT_ID}.svc.id.goog" \
    --logging=SYSTEM,WORKLOAD \
    --release-channel=regular
fi
gcloud container clusters get-credentials "$CLUSTER" --zone="$ZONE"

# ---------------------------------------------------------------------------
# Identity: pods run as Kubernetes service account $KSA, which Workload Identity
# maps to the Google service account $GSA (the same one the HW4 VM used).
step "Workload Identity: Kubernetes SA '$KSA' -> Google SA '$GSA'"
kubectl create serviceaccount "$KSA" --namespace="$K8S_NAMESPACE" \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl annotate serviceaccount "$KSA" --namespace="$K8S_NAMESPACE" --overwrite \
  "iam.gke.io/gcp-service-account=$GSA"
gcloud iam service-accounts add-iam-policy-binding "$GSA" \
  --role=roles/iam.workloadIdentityUser \
  --member="serviceAccount:${PROJECT_ID}.svc.id.goog[${K8S_NAMESPACE}/${KSA}]" >/dev/null

# ---------------------------------------------------------------------------
# `kubectl create deployment` has no flag for the service account, so its pods would
# run as the "default" service account and get no access to the bucket or Pub/Sub.
# Instead of writing a YAML file and editing it by hand, we generate the manifest in
# memory, use sed to insert `serviceAccountName: <KSA>` right above `containers:`
# (with the same indentation), and pipe the result straight into kubectl apply.
# The sed expression works with both GNU sed (Linux) and BSD sed (macOS):
#   h  copy the "      containers:" line to the hold space
#   s  turn the line into "      serviceAccountName: <KSA>"
#   G  append a newline and the saved "      containers:" line
step "Deployment '$DEPLOYMENT' ($REPLICAS replicas)"
kubectl create deployment "$DEPLOYMENT" \
    --namespace="$K8S_NAMESPACE" \
    --image="$IMAGE" \
    --replicas="$REPLICAS" \
    --port="$CONTAINER_PORT" \
    --dry-run=client -o yaml \
  | sed -e "/^ *containers:\$/{h;s/containers:/serviceAccountName: ${KSA}/;G;}" \
  | kubectl apply -f -

kubectl rollout status deployment/"$DEPLOYMENT" --namespace="$K8S_NAMESPACE" --timeout=300s
echo "  pods run as: $(kubectl get deployment "$DEPLOYMENT" --namespace="$K8S_NAMESPACE" \
  -o jsonpath='{.spec.template.spec.serviceAccountName}')"

# ---------------------------------------------------------------------------
step "LoadBalancer service '$DEPLOYMENT' (port $SERVICE_PORT -> $CONTAINER_PORT)"
kubectl get service "$DEPLOYMENT" --namespace="$K8S_NAMESPACE" >/dev/null 2>&1 \
  || kubectl expose deployment "$DEPLOYMENT" --namespace="$K8S_NAMESPACE" \
       --type=LoadBalancer --port="$SERVICE_PORT" --target-port="$CONTAINER_PORT"

echo "  waiting for an external IP (usually 1-2 minutes)..."
EXTERNAL_IP=""
for _ in {1..60}; do
  EXTERNAL_IP=$(kubectl get service "$DEPLOYMENT" --namespace="$K8S_NAMESPACE" \
    -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)
  [[ -n "$EXTERNAL_IP" ]] && break
  sleep 5
done
[[ -n "$EXTERNAL_IP" ]] || { echo "ERROR: service did not get an external IP"; exit 1; }

http_ok=0
for _ in {1..24}; do
  # Any HTTP status (even 404) means a pod is answering through the load balancer
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://${EXTERNAL_IP}:${SERVICE_PORT}/" || true)
  if [[ "$code" != "000" ]]; then http_ok=1; break; fi
  sleep 5
done

# ---------------------------------------------------------------------------
step "Waiting for the error-logger VM"
logger_ok=0
if [[ -n "$LOGGER_PID" ]] && wait "$LOGGER_PID"; then
  for _ in {1..60}; do   # first boot installs packages; allow ~15 min
    if gcloud compute instances get-serial-port-output "$LOGGER_VM" --zone="$ZONE" 2>/dev/null \
        | grep -q "Finished running startup scripts"; then
      logger_ok=1; break
    fi
    sleep 15
  done
else
  echo "  could not create/restart $LOGGER_VM:"; cat /tmp/hw9-logger-vm.log 2>/dev/null || true
fi

# ---------------------------------------------------------------------------
echo
echo "================= Deployment summary ================="
echo "Image:        $IMAGE"
kubectl get deployment,pods,service --namespace="$K8S_NAMESPACE" -o wide
echo
if (( http_ok )); then
  echo "Web server:   RUNNING at http://${EXTERNAL_IP}:${SERVICE_PORT}"
else
  echo "Web server:   NOT RESPONDING at http://${EXTERNAL_IP}:${SERVICE_PORT}"
  echo "  Debug: kubectl logs deployment/$DEPLOYMENT --tail=50"
fi
if (( logger_ok )); then
  echo "Error logger: running on $LOGGER_VM"
else
  echo "Error logger: startup did NOT finish on $LOGGER_VM"
  echo "  Debug: gcloud compute ssh $LOGGER_VM --zone=$ZONE --command='sudo journalctl -u google-startup-scripts.service --no-pager | tail -40'"
fi
echo "  Watch it:   gcloud compute ssh $LOGGER_VM --zone=$ZONE --command='sudo tail -f /var/log/error-logger.log'"
echo
echo "Next:  ./curl-demo.sh      (404 / 501 / 403 demo with curl)"
echo "       ./client-vm.sh 300  (run the provided HTTP client on a VM)"
echo "======================================================="

(( http_ok && logger_ok ))

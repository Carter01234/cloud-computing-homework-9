# Cloud Computing – Homework 9: The Web Server on GKE

> **Disclaimer:** The code and scripts in this repository (the HW9 changes to the
> web server, the Dockerfile, and the deploy / demo / teardown scripts) were
> generated with the help of an AI agent (Claude, by Anthropic).

Builds on Homework 4. The HW4 web server now runs as a container on **Google
Kubernetes Engine** behind a LoadBalancer service. The HW4 banned-country
monitor (`error-logger`) still runs on its own VM and receives forbidden requests
over Pub/Sub. The provided HTTP client runs on a separate VM.

```
 client-vm ──HTTP──▶ LoadBalancer :80 ──▶ file-server pods (x2, GKE) ──▶ Cloud Storage bucket
 browser / curl ──▶                          │   │
                                            │   └─ 404 / 501 / 403 ──▶ Cloud Logging
                                            └─ 403 (banned country) ──▶ Pub/Sub ──▶ error-logger-vm (stdout)
```

## What changed from HW4

* `file-server/file-server.py`: same logic as HW4. Settings can now come from environment
  variables (defaults are the HW4 values), HEAD gets a 501 with no body, and the duplicated
  forbidden-country code in `do_GET` / `do_POST` moved into `reject_forbidden()`.
* `file-server/Dockerfile`, `requirements.txt`: the container image (python:3.12-slim + the 3 Google libraries).
* `deploy.sh`: replaces the HW4 VM deploy script (creates everything for HW9, see below).
* `curl-demo.sh`, `client-vm.sh`, `teardown.sh`, `config.sh`: new.
* `error-logger/`: unchanged from HW4.
* `file-server/startup.sh`: the HW4 VM startup script, no longer used.

## Prerequisites (once)

```bash
gcloud auth login
gcloud components install kubectl gke-gcloud-auth-plugin
```

The service account `web-server-sa`, the bucket `html-files-for-class` and the Pub/Sub
topic `forbidden-requests` / subscription `forbidden-requests-logger` come from HW4;
`deploy.sh` creates the topic and subscription if they are missing and (re)applies the IAM roles.

## Running

```bash
./deploy.sh              # ~10 min the first time: image build, cluster, service, logger VM
./curl-demo.sh           # 200 / 404 / 501 / 403 with curl + the matching Cloud Logging entries
./client-vm.sh 300       # run the provided client on a VM with 300 requests
gcloud compute ssh error-logger-vm --zone=us-central1-a --command='sudo tail -f /var/log/error-logger.log'
./teardown.sh            # delete the cluster and VMs when done
```

## How `deploy.sh` works

1. Enables the APIs and makes sure the Pub/Sub topic/subscription and IAM roles exist.
2. Starts the `error-logger-vm` in the background (same startup script as HW4).
3. Builds the image with **Cloud Build** (`gcloud builds submit`) into Artifact Registry
   (`us-central1-docker.pkg.dev/<project>/hw9-repo/file-server:<timestamp>`). Cloud Build
   builds for linux/amd64, so the image runs on the GKE nodes even though this Mac is arm64.
4. Creates a zonal GKE cluster (2 × e2-medium, `us-central1-a`) with **Workload Identity**.
5. Identity, no YAML files:
   * `kubectl create serviceaccount file-server-ksa`
   * `kubectl annotate serviceaccount file-server-ksa iam.gke.io/gcp-service-account=web-server-sa@...`
   * `gcloud iam service-accounts add-iam-policy-binding web-server-sa@... --role=roles/iam.workloadIdentityUser`
6. Deployment: `kubectl create deployment` has no service-account flag, so the manifest is
   generated in memory with `--dry-run=client -o yaml`, **sed** inserts
   `serviceAccountName: file-server-ksa` above `containers:`, and the result is piped to
   `kubectl apply -f -`:
   ```bash
   kubectl create deployment file-server --image="$IMAGE" --replicas=2 --port=8080 \
       --dry-run=client -o yaml \
     | sed -e "/^ *containers:\$/{h;s/containers:/serviceAccountName: file-server-ksa/;G;}" \
     | kubectl apply -f -
   ```
   (`h` saves the line, `s` turns it into the service-account line, `G` appends the saved
   `containers:` line back. Works with both macOS and GNU sed.)
7. `kubectl expose deployment file-server --type=LoadBalancer --port=80 --target-port=8080`,
   then waits for the external IP and checks that the server answers.

## Viewing logs

```bash
kubectl logs deployment/file-server --tail=50
gcloud logging read 'resource.type="k8s_container" AND resource.labels.container_name="file-server" AND severity>=WARNING' --limit=20
```

In the console: **Logging → Logs Explorer**, query
`resource.type="k8s_container" resource.labels.container_name="file-server" severity>=WARNING`.
404 = WARNING, 501 = ERROR, 403 (banned country) = CRITICAL.

## Running the server locally

```bash
python3 -m venv venv && source venv/bin/activate
pip install -r file-server/requirements.txt
python file-server/file-server.py   # uses your gcloud application-default credentials
```

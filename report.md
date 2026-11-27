# Homework 9: Running the Web Server on Google Kubernetes Engine

**Carter Weinberg** · CS Cloud Computing · Boston University

**Code:** https://github.com/Carter01234/cloud-computing-homework-9
(web server: `file-server/file-server.py`, banned-country monitor: `error-logger/error-logger.py`,
GKE deployment script: `deploy.sh`)

> **Disclaimer:** The HW9 code and scripts were generated with the help of an AI agent
> (Claude, by Anthropic). I reviewed the code and ran every step below myself.

## 1. Overview

This homework builds on Homework 4. The HW4 web server, which serves HTML files from
the Cloud Storage bucket `html-files-for-class`, now runs as a container on Google
Kubernetes Engine (GKE):

* **Web server**: 2 replicas of a Deployment on a 2-node zonal GKE cluster (`hw9-cluster`,
  `us-central1-a`), exposed through a Service of type LoadBalancer on port 80.
  * Existing file: **200**
  * Non-existent file: **404**, logged to Cloud Logging (severity WARNING)
  * PUT, DELETE, HEAD, CONNECT, OPTIONS, TRACE, PATCH: **501**, logged to Cloud Logging (severity ERROR)
  * Request whose `X-country` header is a banned country (North Korea, Iran, Cuba, Myanmar,
    Iraq, Libya, Sudan, Zimbabwe, Syria): **403**, logged (CRITICAL) and published to the
    Pub/Sub topic `forbidden-requests`
* **Second app (banned-country monitor)**: the HW4 `error-logger.py`, unchanged, on the VM
  `error-logger-vm`. It subscribes to `forbidden-requests` and prints each forbidden
  request to its standard output.
* **HTTP client**: the provided `linux-http-client`, run on the VM `client-vm`.

No Kubernetes YAML file is written. All GKE resources are created with `gcloud` and
`kubectl` commands from `deploy.sh`.

## 2. Code changes from Homework 4

The web server is the same as HW4 except:

* Settings (project, bucket, topic, port) can be overridden with environment variables;
  the defaults are the HW4 values.
* HEAD requests get the 501 status without a response body (HEAD responses must not
  have one).
* The forbidden-country handling shared by `do_GET` and `do_POST` moved into one function,
  `reject_forbidden()`.

The 404 and 501 cases were already logged with `google-cloud-logging` in HW4. On GKE,
`client.setup_logging()` writes structured JSON to standard output, and GKE sends it to
Cloud Logging with the right severity and the `status` field in `jsonPayload`.

Container image (`file-server/Dockerfile`): `python:3.12-slim`, installs
`google-cloud-storage`, `google-cloud-logging` and `google-cloud-pubsub` from
`requirements.txt`, copies `file-server.py`, and runs it as a non-root user on port 8080.

## 3. Steps to configure and run

### 3.1 One-time setup

```bash
gcloud auth login
gcloud config set project project-8aeecca0-4f70-4c6b-8e3
gcloud components install kubectl gke-gcloud-auth-plugin
```

The service account `web-server-sa`, the bucket and the Pub/Sub topic/subscription
already exist from Homework 4.

### 3.2 Create and start everything: `./deploy.sh`

All names and sizes are in `config.sh`. The script is safe to re-run, and it does the following:

1. **Enables APIs** (GKE, Artifact Registry, Cloud Build, Pub/Sub, Logging) and makes sure the
   Pub/Sub topic and subscription exist.
2. **Applies IAM roles**:
   * `web-server-sa`: `storage.objectViewer` on the bucket, `pubsub.publisher`,
     `pubsub.subscriber`, `logging.logWriter`.
   * Default compute service account (the GKE nodes): `container.defaultNodeServiceAccount`,
     plus `artifactregistry.reader` on the image repository.
3. **Creates `error-logger-vm`** with the HW4 startup script, which installs
   `google-cloud-pubsub` and runs `error-logger.py`.
4. **Builds the container** with Cloud Build and pushes it to Artifact Registry:
   ```bash
   gcloud builds submit file-server \
     --tag us-central1-docker.pkg.dev/$PROJECT_ID/hw9-repo/file-server:$TAG
   ```
   Cloud Build builds for linux/amd64, which is what the GKE nodes run. A local
   `docker build` on my M-series Mac would make an arm64 image.
5. **Creates the cluster** with Workload Identity enabled:
   ```bash
   gcloud container clusters create hw9-cluster --zone=us-central1-a \
     --num-nodes=2 --machine-type=e2-medium --disk-size=30 \
     --workload-pool=$PROJECT_ID.svc.id.goog
   gcloud container clusters get-credentials hw9-cluster --zone=us-central1-a
   ```
6. **Sets up the pods' identity.** The pods need the same permissions the HW4 VM had. A
   Kubernetes service account is mapped to `web-server-sa` with Workload Identity:
   ```bash
   kubectl create serviceaccount file-server-ksa
   kubectl annotate serviceaccount file-server-ksa \
     iam.gke.io/gcp-service-account=web-server-sa@$PROJECT_ID.iam.gserviceaccount.com
   gcloud iam service-accounts add-iam-policy-binding \
     web-server-sa@$PROJECT_ID.iam.gserviceaccount.com \
     --role=roles/iam.workloadIdentityUser \
     --member="serviceAccount:$PROJECT_ID.svc.id.goog[default/file-server-ksa]"
   ```
7. **Creates the Deployment, using sed to set the identity.** `kubectl create deployment` has
   no option for the service account, so the pods would run as `default` and could not
   read the bucket or publish to Pub/Sub. Instead of saving a YAML file and editing it by
   hand, the script generates the manifest in memory, uses `sed` to insert
   `serviceAccountName: file-server-ksa` above `containers:`, and pipes the result into
   `kubectl apply`:
   ```bash
   kubectl create deployment file-server --image=$IMAGE --replicas=2 --port=8080 \
       --dry-run=client -o yaml \
     | sed -e "/^ *containers:\$/{h;s/containers:/serviceAccountName: file-server-ksa/;G;}" \
     | kubectl apply -f -
   kubectl rollout status deployment/file-server
   ```
   In the sed command, `h` copies the `containers:` line, `s` turns the line into the
   service-account line at the same indentation, and `G` adds the saved `containers:` line
   back below it.
8. **Exposes the Deployment** through a load balancer, then waits for the external IP:
   ```bash
   kubectl expose deployment file-server --type=LoadBalancer --port=80 --target-port=8080
   kubectl get service file-server
   ```

<!-- SCREENSHOT: terminal output of the end of ./deploy.sh (deployment summary) -->

### 3.3 Kubernetes console views

<!-- SCREENSHOT: Kubernetes Engine → Clusters: hw9-cluster -->
<!-- SCREENSHOT: Kubernetes Engine → Workloads: file-server deployment, 2/2 pods running -->
<!-- SCREENSHOT: file-server deployment details (shows image + pods) -->
<!-- SCREENSHOT: Kubernetes Engine → Gateways, Services & Ingress: file-server LoadBalancer with external IP -->

## 4. Demonstration

External IP of the web server: `<EXTERNAL_IP>`

### 4.1 HTTP client on a VM: `./client-vm.sh 300`

The script creates `client-vm` (e2-micro, Ubuntu 24.04, no service account), copies the
provided `linux-http-client` to it with `gcloud compute scp`, and runs:

```bash
./linux-http-client --domain <EXTERNAL_IP> --port 80 --num_requests 300 -i 9999 --bucket none --webdir none
```

<!-- SCREENSHOT: client output (end of results/client-run.txt) -->

The client sends random `X-country` headers, so some of its requests come from banned
countries. Those get a 403 and show up on the error-logger VM:

```bash
gcloud compute ssh error-logger-vm --zone=us-central1-a \
  --command='sudo tail -f /var/log/error-logger.log'
```

<!-- SCREENSHOT: error-logger-vm output with "Forbidden request: {...}" lines -->

### 4.2 404 and 501 with curl: `./curl-demo.sh`

```bash
curl -i http://<EXTERNAL_IP>/does-not-exist.html          # 404
curl -i -X PUT     http://<EXTERNAL_IP>/1.html            # 501
curl -i -X DELETE  http://<EXTERNAL_IP>/1.html            # 501
curl -i -X CONNECT http://<EXTERNAL_IP>/1.html            # 501
curl -i -X OPTIONS http://<EXTERNAL_IP>/1.html            # 501
curl -i -X TRACE   http://<EXTERNAL_IP>/1.html            # 501
curl -i -X PATCH   http://<EXTERNAL_IP>/1.html            # 501
curl -I            http://<EXTERNAL_IP>/1.html            # HEAD -> 501
curl -i -H "X-country: Iran" http://<EXTERNAL_IP>/1.html  # 403
```

<!-- SCREENSHOT: curl output for 404 -->
<!-- SCREENSHOT: curl output for the 501 methods -->

### 4.3 The same errors in Cloud Logging

Logs Explorer query:

```
resource.type="k8s_container"
resource.labels.container_name="file-server"
severity>=WARNING
```

<!-- SCREENSHOT: Logs Explorer showing the 404 (WARNING) and 501 (ERROR) entries -->

### 4.4 Browser

* **200:** open `http://<EXTERNAL_IP>/1.html`
* **404:** open `http://<EXTERNAL_IP>/does-not-exist.html`
* **501:** a browser address bar only sends GET, so the request is sent from the
  DevTools console on the server's page, and the Network tab shows the 501:
  ```js
  fetch("/1.html", { method: "PUT" }).then(r => console.log(r.status))
  ```
* **403 (banned country):** same approach with the header set:
  ```js
  fetch("/1.html", { headers: { "X-country": "Cuba" } }).then(r => console.log(r.status))
  ```

<!-- SCREENSHOT: browser 200 -->
<!-- SCREENSHOT: browser 404 -->
<!-- SCREENSHOT: browser 501 (DevTools Network tab) -->
<!-- SCREENSHOT: browser 403 (DevTools Network tab) -->

## 5. Cleanup

```bash
./teardown.sh
```

This deletes the LoadBalancer service, the cluster, `error-logger-vm` and `client-vm`.
The bucket, the Pub/Sub topic and the service account are kept because HW4 uses them too.

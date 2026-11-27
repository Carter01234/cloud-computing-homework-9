# Shared settings for deploy.sh, client-vm.sh, curl-demo.sh and teardown.sh (sourced, not run).

PROJECT_ID="project-8aeecca0-4f70-4c6b-8e3"
REGION="us-central1"
ZONE="us-central1-a"

# Google service account from HW4 (bucket read, Pub/Sub publish/subscribe, log writing)
GSA_NAME="web-server-sa"
GSA="${GSA_NAME}@${PROJECT_ID}.iam.gserviceaccount.com"

BUCKET="html-files-for-class"
TOPIC="forbidden-requests"
SUBSCRIPTION="forbidden-requests-logger"

# Container image
AR_REPO="hw9-repo"                    # Artifact Registry docker repository
IMAGE_NAME="file-server"

# GKE
CLUSTER="hw9-cluster"
NUM_NODES=2
NODE_MACHINE_TYPE="e2-medium"
NODE_DISK_SIZE_GB=30
K8S_NAMESPACE="default"
KSA="file-server-ksa"                 # Kubernetes service account, mapped to $GSA via Workload Identity
DEPLOYMENT="file-server"
REPLICAS=2
CONTAINER_PORT=8080
SERVICE_PORT=80                       # external port of the LoadBalancer service

# VMs
LOGGER_VM="error-logger-vm"           # runs the second app (banned-country monitor)
LOGGER_MACHINE_TYPE="e2-micro"
CLIENT_VM="client-vm"                 # runs the provided HTTP client
CLIENT_MACHINE_TYPE="e2-micro"

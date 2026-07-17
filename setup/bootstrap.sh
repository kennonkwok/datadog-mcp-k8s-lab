#!/usr/bin/env bash
#
# Bootstrap the local troubleshooting-lab cluster + Datadog Agent.
# Idempotent: safe to re-run. Starts a local single-node cluster, installs the
# Datadog Agent with Kubernetes resource collection on, then plants the faults.
#
# Node sizing: 4 CPU / 4Gi. Rationale — the Datadog agents + small lab pods
# (50m each) fit comfortably, but the analytics-batch pod's 8-CPU request
# CANNOT be satisfied by a 4-CPU node, so it stays Pending on purpose
# (Exercise 4). Do not raise --cpus to 8 or that exercise breaks.

set -euo pipefail

# ---- config (override via env) ----
DRIVER="${DRIVER:-minikube}"                 # minikube | colima
CLUSTER_CPUS="${CLUSTER_CPUS:-4}"
CLUSTER_MEM="${CLUSTER_MEM:-4096}"           # MB
DD_SITE="${DD_SITE:-datadoghq.com}"
DD_CLUSTER_NAME="${DD_CLUSTER_NAME:-mcp-k8s-lab}"
OP_API_KEY_REF="${OP_API_KEY_REF:-}"           # optional: a 1Password `op://` reference, if you use it
AGENT_NS="${AGENT_NS:-datadog}"
HELM_RELEASE="${HELM_RELEASE:-datadog}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MANIFEST_DIR="$(cd "${SCRIPT_DIR}/../manifests" && pwd)"

say()  { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }
die()  { printf '\n\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

# ---- 1. prereqs ----
say "Checking prerequisites"
command -v kubectl >/dev/null || die "kubectl not found. Install it and retry."
command -v helm    >/dev/null || die "helm not found. Install Helm 3 and retry."
if [[ "$DRIVER" == "minikube" ]]; then
  command -v minikube >/dev/null || die "minikube not found. Install it or set DRIVER=colima."
elif [[ "$DRIVER" == "colima" ]]; then
  command -v colima >/dev/null || die "colima not found. Install it or set DRIVER=minikube."
else
  die "Unknown DRIVER '$DRIVER' (expected minikube or colima)."
fi

# ---- 2. resolve the Datadog API key ----
# Default: read from DD_API_KEY in the environment. If OP_API_KEY_REF is set
# (a 1Password `op://vault/item/field` reference) and DD_API_KEY isn't,
# fall back to `op read` — but that's optional, not required.
if [[ -z "${DD_API_KEY:-}" && -n "$OP_API_KEY_REF" ]]; then
  say "Reading Datadog API key from 1Password ($OP_API_KEY_REF)"
  command -v op >/dev/null || die "OP_API_KEY_REF is set but the 1Password CLI (op) isn't installed."
  DD_API_KEY="$(op read "$OP_API_KEY_REF")" || die "Could not read API key. Run 'op signin' and retry."
fi
[[ -n "${DD_API_KEY:-}" ]] || die "DD_API_KEY is not set. Export it, or set OP_API_KEY_REF to a 1Password reference."

# ---- 3. start the local cluster ----
if [[ "$DRIVER" == "minikube" ]]; then
  if minikube status >/dev/null 2>&1; then
    say "minikube already running — reusing it"
  else
    say "Starting minikube (${CLUSTER_CPUS} CPU / ${CLUSTER_MEM}MB)"
    minikube start --cpus="$CLUSTER_CPUS" --memory="$CLUSTER_MEM"
  fi
else
  if colima status >/dev/null 2>&1; then
    say "colima already running — reusing it"
  else
    say "Starting colima with Kubernetes (${CLUSTER_CPUS} CPU / $((CLUSTER_MEM/1024))GB)"
    colima start --kubernetes --cpu "$CLUSTER_CPUS" --memory "$((CLUSTER_MEM/1024))"
  fi
fi

kubectl cluster-info >/dev/null || die "kubectl cannot reach the cluster."

# ---- 4. install the Datadog Agent ----
say "Adding/updating the Datadog Helm repo"
helm repo add datadog https://helm.datadoghq.com >/dev/null 2>&1 || true
helm repo update datadog >/dev/null

say "Installing the Datadog Agent (release '$HELM_RELEASE', namespace '$AGENT_NS')"
kubectl create namespace "$AGENT_NS" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
helm upgrade --install "$HELM_RELEASE" datadog/datadog \
  --namespace "$AGENT_NS" \
  --values "${SCRIPT_DIR}/datadog-values.yaml" \
  --set datadog.apiKey="$DD_API_KEY" \
  --set datadog.site="$DD_SITE" \
  --set datadog.clusterName="$DD_CLUSTER_NAME" \
  --wait --timeout 5m

# ---- 5. wait for agents ----
say "Waiting for the cluster agent to be Ready"
kubectl rollout status deploy -n "$AGENT_NS" -l app.kubernetes.io/component=cluster-agent --timeout=180s || true
say "Waiting for the node agent to be Ready"
kubectl rollout status daemonset -n "$AGENT_NS" -l app.kubernetes.io/component=agent --timeout=180s || true

# ---- 6. plant the faults ----
say "Applying the planted-fault workloads (namespaces k8s-lab and k8s-lab-quota)"
kubectl apply -f "$MANIFEST_DIR/"

# ---- 7. done + how to verify ----
CLUSTER_AGENT_POD="$(kubectl get pods -n "$AGENT_NS" -l app.kubernetes.io/component=cluster-agent -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
cat <<EOF

$(say "Bootstrap complete")
Cluster name (scope_filter): $DD_CLUSTER_NAME
Datadog site:                $DD_SITE

VERIFY orchestratorExplorer is on (should NOT say Disabled):
  kubectl exec -n $AGENT_NS ${CLUSTER_AGENT_POD:-<cluster-agent-pod>} -- agent status | grep -A5 "Orchestrator Explorer"

CONFIRM data via the MCP (in your AI client):
  "Using Datadog, list Kubernetes resources in the k8s-lab namespace."

INGESTION LAG: orchestrator data takes ~3-5 minutes to land in Datadog after
this finishes. If the MCP returns nothing, wait and retry — don't assume it's broken.

Then open lab-guide.md and start Exercise 1.
EOF

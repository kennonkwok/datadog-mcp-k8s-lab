#!/usr/bin/env bash
#
# Tear down the troubleshooting lab. By default just removes the workloads and
# the Datadog Agent. Pass --delete-cluster to also destroy the local cluster.

set -euo pipefail

DRIVER="${DRIVER:-minikube}"
AGENT_NS="${AGENT_NS:-datadog}"
HELM_RELEASE="${HELM_RELEASE:-datadog}"
DELETE_CLUSTER=false
[[ "${1:-}" == "--delete-cluster" ]] && DELETE_CLUSTER=true

say() { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }

say "Removing planted-fault workloads (namespaces k8s-lab and k8s-lab-quota)"
kubectl delete namespace k8s-lab --ignore-not-found
kubectl delete namespace k8s-lab-quota --ignore-not-found

say "Uninstalling the Datadog Agent"
helm uninstall "$HELM_RELEASE" -n "$AGENT_NS" 2>/dev/null || true
kubectl delete namespace "$AGENT_NS" --ignore-not-found

if [[ "$DELETE_CLUSTER" == true ]]; then
  say "Deleting the local cluster ($DRIVER)"
  if [[ "$DRIVER" == "minikube" ]]; then
    minikube delete
  else
    colima delete --force
  fi
else
  say "Left the local cluster running. Re-run with --delete-cluster to destroy it."
fi

say "Teardown complete"

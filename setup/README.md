# Setup — MCP Kubernetes troubleshooting lab

Stands up a local single-node cluster with the Datadog Agent (Kubernetes
resource collection on) and plants the seven faults the lab diagnoses, across
two namespaces: `k8s-lab` (exercises 1-5, 7) and `k8s-lab-quota` (exercise 6,
kept separate because a ResourceQuota applies to its whole namespace and would
otherwise block pod creation for every other exercise sharing it).

## Prerequisites

- `minikube` **or** `colima` (Docker runtime)
- `kubectl`, `helm` (v3)
- A Datadog API key, exported as `DD_API_KEY` (or resolvable via `OP_API_KEY_REF`
  if you use the 1Password CLI — see `bootstrap.sh`)
- An AI client wired to the Datadog MCP server with the `core` + `kubernetes`
  toolsets (see `../lab-guide.md` §3)

## Run

```bash
export DD_API_KEY=<your Datadog API key>
./bootstrap.sh                 # minikube by default
DRIVER=colima ./bootstrap.sh   # or colima
```

Takes ~5–8 min (cluster start + Helm install). When it finishes, wait
**another ~3–5 min** for orchestrator data to reach Datadog before starting
the exercises — this ingestion lag is normal and is itself a teaching point.

## Verify orchestratorExplorer is actually on

This is the hard prerequisite. If it's off, the MCP `kubernetes` tools return
empty and nothing in the lab works.

```bash
CLUSTER_AGENT=$(kubectl get pods -n datadog -l app.kubernetes.io/component=cluster-agent -o jsonpath='{.items[0].metadata.name}')
kubectl exec -n datadog "$CLUSTER_AGENT" -- agent status | grep -A5 "Orchestrator Explorer"
```

Expect a `ClusterID` and resource counts — **not** `Disabled`.

Then confirm end to end through the MCP, in your AI client:

> *"Using Datadog, list Kubernetes resources in the k8s-lab namespace."*

If `k8s-lab` and its workloads come back, the environment is ready. Repeat with
`k8s-lab-quota` in the query to also confirm Exercise 6's namespace.

## Node sizing (don't change casually)

`bootstrap.sh` starts a **4 CPU / 4Gi** node. The `analytics-batch` workload
requests **8 CPU** and must stay `Pending` for Exercise 4. Raising `--cpus` to
8 would let it schedule and break that exercise. Everything else requests
50–100m and fits easily.

## Teardown

```bash
./teardown.sh                    # remove workloads + agent, keep the cluster
./teardown.sh --delete-cluster   # also destroy the local cluster
```

## Config overrides

All via env vars: `DRIVER`, `CLUSTER_CPUS`, `CLUSTER_MEM`, `DD_SITE`,
`DD_CLUSTER_NAME`, `DD_API_KEY`, `OP_API_KEY_REF`, `AGENT_NS`, `HELM_RELEASE`.
Set `DD_SITE` to match your org's site if it isn't US1.

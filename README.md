# Datadog MCP Kubernetes Troubleshooting Lab

A hands-on lab for diagnosing common Kubernetes failures using **only the [Datadog MCP server](https://docs.datadoghq.com/bits_ai/mcp_server/setup/)** — no `kubectl` against the broken cluster.

Seven planted faults across two namespaces, exercised through an AI client (Claude Code, Cursor, etc.) wired to Datadog's `core` and `kubernetes` MCP toolsets: CrashLoopBackOff, OOMKilled, a stuck rollout, an unschedulable pod, ImagePullBackOff, a namespace ResourceQuota rejection, and a broken HPA — plus a workload-inventory exercise using `group_by`.

Start here: **[`lab-guide.md`](./lab-guide.md)**

## Why

Diagnosing Kubernetes failures through an AI agent that only has API/observability access — not a live kubeconfig — is an increasingly common operating model. This lab builds that muscle: find the broken resource, describe it, read its manifest, and pull the logs/metrics/events that confirm root cause, entirely through Datadog's stored resource data.

It also documents real gaps in the current MCP `kubernetes` toolset (e.g. `resourceQuota`/`limitRange` aren't queryable at all) discovered while building and verifying the exercises live.

## Layout

```
lab-guide.md            Start here — prerequisites, exercises, answer key
setup/                  bootstrap.sh (local cluster + Datadog Agent), teardown.sh
manifests/              The seven planted-fault Kubernetes manifests
verify.yaml             Environment verification contract (what "ready" looks like)
```

## Quick start

```bash
export DD_API_KEY=<your Datadog API key>
cd setup && ./bootstrap.sh
```

Then open [`lab-guide.md`](./lab-guide.md) and work through the exercises. Requires `minikube` or `colima`, `kubectl`, `helm`, and an AI client connected to the Datadog MCP server.

## License

MIT — see [LICENSE](./LICENSE).

# Lab: Troubleshoot Kubernetes with the Datadog MCP server

**Author:** Kennon Kwok | **Status:** Draft v1 — structured so it can be adapted into a hosted training-platform track (see appendix)

**Audience:** SEs and TS staff. No prior MCP experience assumed. Working `kubectl` familiarity assumed.

**Time:** ~60–75 min (after setup) for all 7 exercises

---

## Contents

1. [What you'll learn](#1-what-youll-learn)
2. [The one idea that makes this click](#2-the-one-idea-that-makes-this-click)
3. [Prerequisites](#3-prerequisites)
4. [The three Kubernetes tools](#4-the-three-kubernetes-tools)
5. [Exercises](#5-exercises)
6. [Answer key](#6-answer-key)
7. [Debrief: how to use this in the field](#7-debrief-how-to-use-this-in-the-field)
8. [Appendix: mapping to Instruqt challenges](#appendix-mapping-to-instruqt-challenges)

---

## 1. What you'll learn

Customers are shifting to an agent-first operating model for infrastructure — letting an AI agent query and diagnose their systems instead of operating tooling by hand. Kubernetes troubleshooting is one of the first places this shows up: the failure modes are well-known and the diagnostic signal (status, events, manifests) is structured enough for an agent to reason over reliably.

This lab gives you hands-on reps at that exact workflow. Diagnose seven common Kubernetes failures **using only the Datadog MCP server** — no `kubectl` against the broken cluster. Five are classic incident-response scenarios (crashes, OOMs, stuck rollouts, scheduling, image pulls); two are proactive/capacity scenarios (namespace quotas, autoscaling) that map to where real field usage is actually growing, not just where incidents happen. By the end you can drive an AI client (Claude Code, Cursor, etc.) through a real triage: find the broken resource, describe it, read its manifest, and pull the logs, metrics, or events that confirm root cause.

This is the exact position you're in on a customer call: they describe a symptom, you have Datadog access but no kubeconfig — and increasingly, their own platform team is troubleshooting this way too. This lab builds that reflex, and gives you the reps to speak credibly to how agent-mediated troubleshooting changes the operating model.

## 2. The one idea that makes this click

The `kubernetes` toolset reads **Datadog's stored resource data** — the same backend that powers Kubernetes Explorer / the Orchestrator Explorer. It does **not** touch the live cluster.

Two consequences, and they shape every exercise:

- **You can triage a cluster you have no access to.** No kubeconfig, no cluster creds, no VPN. If the customer's agent is reporting to Datadog, you can inspect it. That's the superpower — and it's why this beats "just run `kubectl`."
- **The tools are read-only. Every exercise ends at a root-cause diagnosis, not a fix.** You'll identify *why* something is broken. Applying the fix is a separate, human-authorized step outside these tools.

> **Because the data comes from Datadog, not the API server, there is ingestion lag.** After you plant a fault, give it a few minutes before the MCP tools reflect it. This is realistic — it's the same lag a customer's data has.

## 3. Prerequisites

Run the bootstrap in [`setup/`](./setup/README.md) **first**. It:

- starts a local single-node cluster (minikube or colima),
- installs the Datadog Agent with **Kubernetes resource collection (`orchestratorExplorer`) enabled**, reporting to your Datadog org,
- sizes the node so a small pod schedules but an 8-core request stays Pending (Exercise 4 depends on this).

> **Hard prerequisite:** if `orchestratorExplorer` is off, `search_datadog_k8s_resources` returns **nothing** and the whole lab fails. The bootstrap enables it; verify it's on before starting (the setup README shows how).

You also need an AI client connected to the Datadog MCP server with the `core` and `kubernetes` toolsets enabled. In Claude Code:

```
/plugin install datadog@claude-plugins-official
/ddsetup          # completes the OAuth flow
/ddtoolsets       # enable: core, kubernetes
```

Confirm the connection with a warm-up prompt:

> *"Using Datadog, list all Kubernetes namespaces you can see."*

If `k8s-lab` isn't listed yet, the agent's data hasn't landed — wait and retry.

## 4. The three Kubernetes tools

| Tool | `kubectl` analog | Use it to… |
|---|---|---|
| `search_datadog_k8s_resources` | `kubectl get --field-selector` | Find resources across clusters by **status, tag, or namespace** |
| `describe_datadog_k8s_resource` | `kubectl describe` | See **requests/limits, tags, labels, restart counts, manifest history** |
| `get_datadog_k8s_manifest` | `kubectl get -o yaml` | Read the **full YAML** (JSONPath-scopeable) to confirm a misconfig |

The pattern for almost every triage: **search** (find it) → **describe** (see what's wrong) → **manifest** or **core logs/metrics** (confirm root cause).

**One distinction that trips people up:** the `kubernetes` tools return resource *specs and status* (including waiting/terminated reasons like `CrashLoopBackOff`, `ImagePullBackOff`, `Pending`). Kubernetes *Events* — `FailedScheduling`, `Failed to pull image` — are a **different data path**, and you read them through the **`core`** toolset (an events search), not through `describe`. Logs and metrics are `core` too. So a full triage often spans both toolsets; the exercises below are built to work that way.

**A second gotcha in this lab specifically:** these manifests don't set unified service tagging (no `DD_SERVICE`/`tags.datadoghq.com/service`), so `service:<name>` won't reliably find a pod's logs — a plain `busybox` or `nginx` container's `service` tag defaults to the image/container name, not the Kubernetes workload name. Query logs by **`kube_deployment:<name>`** (or `pod_name:<name>`) instead. This is realistic: plenty of customer clusters aren't fully tagged either, and knowing the fallback query is part of the skill.

**A third gotcha, specific to events:** Kubernetes Events searched via `core` don't reliably carry the same `kube_deployment`/`service` tags that resource data does — a tag-scoped events query can come back empty even when the event exists. If a `core` events search returns nothing, fall back to a **plain-text query on the resource name** (e.g. `analytics-batch`) before concluding the event isn't there.

**A fourth gotcha — a real toolset gap, not just a lab quirk:** `resourceQuota` and `limitRange` are **not supported `kind` values** in any of the three `kubernetes` tools. If a namespace has a ResourceQuota blocking pod creation, you cannot search for it, describe it, or read its manifest through this toolset at all — you have to infer its existence and limits from the affected Deployment's status plus `core` events. Exercise 6 below is built around this gap. Quota/governance visibility is a real limitation worth knowing before you rely on this toolset for that kind of triage.

You do **not** type tool names. You ask in plain language; the client picks the tool. The prompts below are written that way on purpose.

---

## 5. Exercises

Each exercise gives you a symptom and a starting prompt. Work it with the MCP client, write down your **root-cause diagnosis**, then check the answer key. Don't peek first.

Apply all planted faults at once (or one per challenge if running as Instruqt):

```bash
kubectl apply -f manifests/
# creates the k8s-lab-quota namespace too (Exercise 6) — no separate step needed
# wait ~3–5 min for Datadog ingestion before starting
```

### Exercise 1 — "Checkout is down"

**Symptom:** The `payments` team says `checkout-api` won't stay up.

**Starting prompt:**
> *"Using Datadog, find pods in the k8s-lab namespace that are not running normally, and tell me what's wrong with checkout-api."*

**Goal:** State the failure type and the actual reason the container won't start. *(Hint: the pod status tells you it's restarting; only one tool tells you why.)*

---

### Exercise 2 — "This service keeps restarting under load"

**Symptom:** `image-resizer` restarts constantly. The team swears the code is fine.

**Starting prompt:**
> *"Look at image-resizer in k8s-lab. Why does it keep restarting? Check its resource limits against what it's actually using."*

**Goal:** Name the failure type and whether this is a limit-too-low problem or a leak. Say which config field you'd change. *(If the usage metric comes back empty, don't stall on it — that's expected for a container that OOMs faster than metrics sample; keep going with `describe` and the manifest.)*

---

### Exercise 3 — "We deployed 20 minutes ago and it's still not live"

**Symptom:** A `payment-gateway` rollout hasn't completed. The pods are *running* — but traffic isn't shifting.

**Starting prompt:**
> *"The payment-gateway rollout in k8s-lab seems stuck. The pods are running but the deployment isn't progressing. What's blocking it?"*

**Goal:** Explain why running pods still block a rollout. Point to the exact manifest field responsible. *(This one has no crash and no error log — resist the urge to look for one.)*

---

### Exercise 4 — "New workload is stuck in Pending"

**Symptom:** `analytics-batch` never schedules.

**Starting prompt:**
> *"analytics-batch in k8s-lab is stuck Pending. Show me the scheduling events and the node capacity, and tell me why it won't schedule."*

**Goal:** State why the scheduler can't place the pod, backed by the specific request value and the node's capacity.

---

### Exercise 5 — "Pods won't even start — no logs at all"

**Symptom:** `notification-worker` never comes up, and there are no application logs.

**Starting prompt:**
> *"notification-worker in k8s-lab isn't starting and has no logs. Find out why the container never runs."*

**Goal:** Name the failure type and the specific misconfiguration. Explain why there are no application logs.

---

### Exercise 6 — "New service deploy is silently failing"

**Symptom:** `reporting-service` was deployed to the `k8s-lab-quota` namespace 5 minutes ago. It's never come up, and there's no pod to describe.

**Starting prompt:**
> *"reporting-service in k8s-lab-quota was deployed a few minutes ago and never came up. There's no pod for it — find out why."*

**Goal:** Name the failure type and the specific limit being hit. Explain why this tool path is different from every prior exercise — what object is actually enforcing the limit, and why can't you query it directly?

---

### Exercise 7 — "Autoscaler isn't scaling, and give me a health overview of the namespace"

**Symptom:** `web-frontend`'s HPA never adds replicas even under load. Separately, the `payments` and `platform` team leads want a one-line health summary of everything running in `k8s-lab`.

**Starting prompt:**
> *"web-frontend-hpa in k8s-lab never scales web-frontend up. Why not? Also, give me a quick inventory of deployments in k8s-lab grouped by team, so I can see which teams have unhealthy workloads."*

**Goal:** Name the HPA's blocking condition and the exact misconfigured field. Then use the inventory view to say which teams currently have zero available replicas — without describing each deployment individually.

---

## 6. Answer key

<details>
<summary><b>Exercise 1 — CrashLoopBackOff</b></summary>

- **Failure type:** `CrashLoopBackOff`.
- **Root cause:** the container exits 1 on startup because a required config value (`DATABASE_URL`) is missing. The container logs show `FATAL: required config DATABASE_URL is not set`.
- **Tool path (verified live):** `search_datadog_k8s_resources` with `pod_status:crashloopbackoff kube_namespace:k8s-lab` → `describe_datadog_k8s_resource` (14 restarts, requests/limits fine — rules out a resourcing cause) → **`core` logs search on `kube_deployment:checkout-api`** (not `service:checkout-api` — this pod has no unified service tagging) for the actual failure message. The status alone doesn't tell you *why*; the logs do.
- **Teaching point:** status → describe gets you the *what*; you almost always need logs for the *why*. And when a log query by `service:` comes back empty, don't conclude logs aren't flowing — fall back to `kube_deployment:` or `pod_name:`.
</details>

<details>
<summary><b>Exercise 2 — OOMKilled</b></summary>

- **Failure type:** `OOMKilled` — and `describe_datadog_k8s_resource` surfaces this directly in its `Status` field, no guessing required.
- **Root cause:** the workload allocates ~150Mi but the memory **limit** is 64Mi (confirmed via `describe` and `get_datadog_k8s_manifest`). Fix direction: raise `resources.limits.memory`.
- **Tool path (verified live):** `search_datadog_k8s_resources` (`pod_status:oomkilled`) → `describe_datadog_k8s_resource` (Status: OOMKilled, 19 restarts, Memory Limits: 64Mi — this alone is enough to diagnose) → `get_datadog_k8s_manifest` to confirm the limit in source YAML.
- **Where this differs from the ideal case — verified live:** the `core` container memory metric (`container.memory.usage`) returned **no data** for this pod. A pod that OOMs and restarts within seconds can crash faster than the runtime-metrics sampling interval, so there's often nothing to plot. Don't chase a metric trend that isn't there — `describe`'s `OOMKilled` status plus the manifest limit is the reliable signal for a fast-crashing container. The metric trend matters more for a *slow* leak (gradual climb toward the limit over minutes/hours), where you'd actually catch samples.
- **Teaching point:** distinguishing "limit too low" from "memory leak" is the diagnosis customers pay for. For a fast, repeated OOM, `describe` + manifest settles it. Reach for the metric trend only when the failure is slow enough to sample — and know that a genuinely empty metric is itself informative, not a dead end.
</details>

<details>
<summary><b>Exercise 3 — Stuck rollout (failing readiness probe)</b></summary>

- **Failure type:** rollout stuck / `ProgressDeadlineExceeded`; pods Running but never Ready.
- **Root cause:** the readiness probe hits `GET /healthz`, but the container (nginx) returns 404 there. Pods never pass readiness, so the Deployment never reports available replicas and the rollout can't complete. Fix direction: correct the probe path.
- **Tool path:** `search_datadog_k8s_resources` (deployment with unavailable replicas / in-progress rollout) → `describe_datadog_k8s_resource` (Ready 0/2, no crashes) → `get_datadog_k8s_manifest` scoped to the `readinessProbe`.
- **Teaching point:** "running" ≠ "ready." No crash and no error log here — the answer is entirely in the manifest.
</details>

<details>
<summary><b>Exercise 4 — Unschedulable (insufficient CPU)</b></summary>

- **Failure type:** `Pending` — unschedulable; `FailedScheduling` / `Insufficient cpu`.
- **Root cause:** the pod requests **8 CPU**, which exceeds the single node's *entire* allocatable capacity (~4 CPU here — derivable from `describe`'s "CPU Requests/Capacity" percentage against current requests). The scheduler has nowhere to place it, and it's not a transient crunch preemption could fix. Fix direction: lower `requests.cpu` or add a node with enough capacity.
- **Tool path (verified live):** `search_datadog_k8s_resources` (pod is `Pending`) → `describe_datadog_k8s_resource` on the node (read "CPU Requests/Capacity %" to back into total allocatable) → `get_datadog_k8s_manifest` (confirm `requests.cpu: "8"`) → compare request vs. node capacity — *that comparison alone is a complete diagnosis*. For the confirming event, a **`core` events search on plain text (e.g. `analytics-batch`)** returns `FailedScheduling: ... Insufficient cpu`. A tag-scoped query like `kube_deployment:analytics-batch` came back empty against this event in testing — events here aren't reliably tagged the same way resource data is, so fall back to a name/text search rather than assuming the tag filter works.
- **Teaching point:** unschedulable is a *capacity* story — you must read both the request and the node, not just the pod. The event is nice confirmation, but the request-vs-capacity math is the real answer — and don't over-trust tag filters on events; text search is the reliable fallback.
</details>

<details>
<summary><b>Exercise 5 — ImagePullBackOff</b></summary>

- **Failure type:** `ImagePullBackOff` / `ErrImagePull` (a container **waiting reason** — part of pod status).
- **Root cause:** the image tag `nginx:v99-does-not-exist` isn't in the registry, so the kubelet can't pull it. No application logs exist because the container never starts. Fix direction: correct the image reference.
- **Tool path (guaranteed signals first):** `search_datadog_k8s_resources` (pod not Running, waiting reason `ImagePullBackOff`) → `get_datadog_k8s_manifest` (confirm the bad `image:` value — this is the root cause) → optionally a **`core` events search** for the `Failed to pull image` event with the registry detail (events come from the core toolset, not `describe`).
- **Teaching point:** "no logs" is itself a clue — it points to a pre-start failure (image or scheduling), not an app failure. The waiting reason + manifest image tag are enough; the event just adds registry specifics.
</details>

<details>
<summary><b>Exercise 6 — Namespace ResourceQuota rejection</b></summary>

- **Failure type:** admission-time rejection — `FailedCreate` on the ReplicaSet. **No Pod object is ever created**, which is what makes this different from every other exercise: there is nothing to search for at the pod level at all.
- **Root cause:** the `k8s-lab-quota` namespace has a `ResourceQuota` (`team-data-quota`) capping total CPU requests at 500m. `reporting-service` requests 1 CPU on its own — over the cap before anything else in the namespace is counted. The API server's admission control blocks pod creation outright.
- **Tool path (verified live):** `search_datadog_k8s_resources` (kind `deployment`, `kube_namespace:k8s-lab-quota`) shows `reporting-service` with `Available: 0`, `Ready: 0/1`, rollout status `recentlyfailed` — this much is visible without ever finding a pod. Then a **`core` events search on plain text (`reporting-service`)** returns the exact message: `Error creating: pods "..." is forbidden: exceeded quota: team-data-quota, requested: requests.cpu=1, used: requests.cpu=0, limited: requests.cpu=500m`. That event is the *only* place the 500m limit appears — you cannot query it any other way.
- **The real gap, not just a lab quirk:** `resourceQuota` is **not a supported `kind`** in `search_datadog_k8s_resources`, `describe_datadog_k8s_resource`, or `get_datadog_k8s_manifest` — confirmed against the live tool schema. The ResourceQuota object itself is completely invisible to this toolset. You can diagnose *that* something is capping the namespace and *what the cap is* (from the event text), but you can never directly inspect the ResourceQuota resource, see what else is consuming the quota, or read its manifest. This is a genuine toolset gap worth knowing about before you promise a customer full quota/governance visibility through this path.
- **Teaching point:** not every failure has a Pod to search for. When a Deployment shows `Available: 0` with no matching pod anywhere, suspect admission-time rejection (quota, or a validating webhook) before assuming a scheduling or runtime problem — and know that quota diagnosis today depends entirely on event text, not a queryable resource.
</details>

<details>
<summary><b>Exercise 7 — HPA misconfig + workload inventory</b></summary>

- **Failure type:** HPA `AbleToScale: False`, reason `FailedGetScale`. Desired/current replicas both 0; `web-frontend` itself is healthy (2/2 Running) — the deployment and the autoscaler are two separate diagnoses.
- **Root cause:** the HPA's `scaleTargetRef.name` is `web-frontend-svc`, but the real Deployment is named `web-frontend`. The HPA controller can never resolve a scale target, so it never scales anything, regardless of load or metrics availability.
- **Tool path (verified live):** `search_datadog_k8s_resources` (kind `horizontalPodAutoscaler`, `kube_namespace:k8s-lab`) — the `kube_condition_abletoscale:false` tag is visible directly in the **search** results, no `describe` needed. `describe_datadog_k8s_resource` adds the same boolean condition and the `Reference: Deployment/web-frontend-svc` field (the wrong name, right there) but **not** the human-readable reason string. For the exact message (`"the HPA controller was unable to get the target's current scale: deployments.apps \"web-frontend-svc\" not found"`), you need a **`core` events search** (plain text `web-frontend-hpa`) — `FailedGetScale` events aren't reliably tag-filterable, same gotcha as the other exercises.
- **Workload inventory, verified live:** `search_datadog_k8s_resources` (kind `deployment`, `kube_namespace:k8s-lab`, `group_by: ["team"]`) returns per-team aggregates in one call — `available_replicas`, `ready_replicas`, `current_desired_replicas` per group. In this lab it immediately surfaces that `data`, `payments`, and `media` all have 0 available replicas, without describing a single resource individually. This is the "give me an inventory" pattern, distinct from "diagnose this one broken thing."
- **A stale-data gotcha, verified live:** a deleted/recreated resource's old record can still appear in search results tagged `kube_deleted:true` alongside the current one. If a query returns two records for the same name, filter to `kube_deleted:false` — don't assume the first result is current.
- **Teaching point:** an HPA that "isn't scaling" is a `scaleTargetRef` and naming problem far more often than a metrics problem — check the reference before chasing metrics-server issues. And `group_by` turns "check every deployment one at a time" into a single query — reach for it whenever the ask is inventory/health-overview shaped rather than single-resource-shaped.
</details>

## 7. Debrief: how to use this in the field

- **The demo one-liner:** "I don't have access to your cluster, but your agent reports to Datadog — let me look." Then run the triage live. That moment lands hard with platform teams.
- **Position against `kubectl`:** the MCP path works across *every* cluster the customer has in Datadog at once, with no per-cluster access. Cross-cluster search (`search_datadog_k8s_resources` with a status filter) has no clean `kubectl` equivalent.
- **Have the strategic conversation, not just the demo.** Customers are moving to agent-mediated operations. Be ready to talk about what an agent needs from the observability layer to diagnose well — structured resource state, events, logs, not just dashboards — and where Datadog fits as the data substrate under that agent.
- **Know the boundary.** These tools diagnose; they don't remediate. Say so plainly — it builds trust and it's the honest scope.
- **Know the toolset's current gaps too.** ResourceQuota/LimitRange objects aren't queryable at all (Exercise 6). If a customer's question is quota/governance-shaped, be upfront that today's diagnosis path goes through Deployment status + events text, not a direct quota query — and flag it as a roadmap gap rather than papering over it.

## Appendix: adapting this into a hosted training platform

Each exercise is already structured as a self-contained challenge, so this maps cleanly onto most hosted lab/training platforms (e.g. Instruqt-style sandboxed challenge tracks):

| Platform piece | Source in this repo |
|---|---|
| Track setup script | `setup/bootstrap.sh` (start cluster + install agent) |
| Per-challenge setup | `kubectl apply -f manifests/0N-*.yaml` |
| Challenge assignment | the "Symptom" + "Starting prompt" + "Goal" blocks above |
| Solution / review | the matching answer-key entry |
| Check script | assert the learner recorded the correct failure type + root cause (see `verify.yaml` for the environment contract that must be satisfied) |

**Before migrating to a hosted platform, confirm:** (1) your MCP client's auth flow works inside that platform's sandboxed environment (OAuth may need to swap to a scoped service token); (2) ingestion lag fits the challenge timer — pre-seed faults in track setup, not per-challenge, if the timer is tight.

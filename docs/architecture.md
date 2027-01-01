# Architecture

Foundry is an autonomous software engineering platform. This document describes the
**agreed Phase 0 architecture**: a modular Rails monolith for orchestration and a
separate restricted worker for agent execution. Nothing below is implemented until the
corresponding backlog tickets land.

## Goals

Long term, Foundry should coordinate agents that analyse repositories, plan work,
implement features, test, review, fix defects, deploy, and learn from outcomes. Forge
is the first managed application. Phase 0 proves **technical feasibility** of task
execution—not full product capabilities.

## Architectural principles

- **Rails owns deterministic orchestration** (state, queues, APIs, persistence).
- **Execution harnesses are replaceable** (fake runner first, then OpenCode).
- **Avoid speculative abstractions** (no plugin frameworks in Phase 0).
- **Untrusted output stays untrusted** (patches are artifacts, never auto-applied in
  `app`).
- **Unknown model cost stays unknown** (store `null`, not zero).

## Technology (Phase 0)

| Layer | Choice |
| --- | --- |
| Application | Rails 8, Ruby 3.4 |
| Database | PostgreSQL 17 |
| Jobs | Solid Queue |
| Tests / lint | RSpec, RuboCop |
| UI (minimal) | Hotwire, Tailwind (scaffold only) |
| Local infra | Docker Compose |
| Agent CLI | OpenCode 2.7 (worker only) |
| Initial model provider (target) | OpenAI via OpenCode—**credential unresolved** |

See [decisions/](decisions/) for worker isolation and execution harness choices.

## Trust zones

```mermaid
flowchart TB
  subgraph trusted [Trusted zone app container]
    rails[Rails monolith]
    sq[Solid Queue supervisor]
    pg[(PostgreSQL)]
  end
  subgraph restricted [Restricted zone worker container]
    sup[Worker supervisor]
    opencode[OpenCode subprocess]
    fix[Fixture workspace tmpfs]
  end
  host[Trusted host operator]
  egress[Approved egress path]
  api[Model provider]

  rails --> pg
  sq --> pg
  host -->|"compose run --rm"| sup
  sup -->|"HTTPS worker API only"| rails
  sup --> opencode
  opencode --> fix
  opencode -.-> egress
  egress -.-> api
```

| Zone | Who | Holds secrets | Network |
| --- | --- | --- | --- |
| Trusted `app` | People and Rails | Database credentials; dev OpenCode/gh volumes (humans only) | Default Compose network + DB |
| Restricted `worker` | Supervisor + OpenCode | Claim input; execution token; approved provider credential mechanism only | `execution` network to `app`; egress per FND-007/FND-009 |
| Trusted host | Operator | Docker socket (not in `app`) | Starts workers |

The dev container is **not** a sandbox. Autonomous code never runs there in Phase 0.

## Worker trust and authority (REV-001)

Authority flows **inward to Rails** for durable truth. Nothing in the worker zone is a
trusted authority for whether an execution succeeded.

| Actor | Role | Trusted for |
| --- | --- | --- |
| **Rails application** | Orchestration, persistence, lifecycle rules | Execution state, deadlines, cancellation, accepted results, billing fields |
| **Worker supervisor** | Claim, supervise OpenCode, call worker API | Nothing durable—only submits evidence Rails validates |
| **OpenCode subprocess** | Harness; runs tools and model calls | Nothing |
| **Generated commands** (shell/tools inside OpenCode) | Mutate fixture workspace only | **Not** execution success, status, or patch integrity |
| **Model provider** | Inference | Model output only; not Foundry execution state |

**Credential ownership**

| Credential | Owner | Notes |
| --- | --- | --- |
| Database credentials | Trusted `app` environment only | Never on worker |
| Developer credentials (Git, SSH, gh, dev OpenCode volumes) | Outside autonomous workers | Never mounted on worker |
| Claim credential | Rails issues; supervisor presents once | Single-use, short-lived; hashed at rest |
| Execution credential | Rails issues at claim; **supervisor holds** | Scoped to one execution; bearer for worker API |
| Provider credential | Approved mechanism only (FND-009 Checkpoint B) | Not assumed present; not required for fake runner; **no mandatory model gateway** in Phase 0 |

**Process environment:** the supervisor must start OpenCode with a **deliberately
constructed child environment** (explicit allowlist of variables). Clearing or filtering
parent `ENV` does **not** guarantee isolation between processes with equivalent UID,
capabilities, and filesystem view in the same container.

**Same-container supervision limits:** supervisor and OpenCode share the worker
container kernel namespace. A compromised OpenCode process is not contained by env
filtering alone. Phase 0 mitigates with fixture-only repos, network separation from DB,
and mandatory isolation checks—not by treating the container as a hostile-code sandbox.

**Live model execution** requires **accepted credential handling** and **verified
network egress controls** (FND-007 mandatory checks, FND-009 Checkpoint B). Checkpoint
A (stub provider) does not satisfy this bar.

See [decisions/0001-worker-isolation.md](decisions/0001-worker-isolation.md) for
isolation verification requirements.

## Major components

### Rails application (modular monolith)

Responsibilities:

- Accept a **development task** and create an **execution** record.
- Enqueue **preparation** and **fake** jobs via Solid Queue.
- Expose a narrow **worker API** (claim, heartbeat, events, result).
- Persist **execution events**, terminal **status**, **patches**, and **usage** fields.
- Apply **cancellation**, **deadlines**, and **lease expiry** via schedulers.
- Provide minimal UI or console paths to trigger demos (not a full dashboard).

Out of scope in Phase 0: multi-tenant auth, PR automation, deployment.

### Solid Queue

- Runs in-process jobs (fake runner, preparation, sweepers).
- Does **not** block a worker for the full OpenCode duration; the worker is a separate
  process/container polled via HTTP.
- On abrupt worker death, executions move to `lost` after lease expiry (Solid Queue’s
  own job interruption semantics apply only to in-process jobs).

### Worker container (`worker` service, future)

- **Provisioning:** trusted host runs `docker compose run --rm --no-deps worker` with
  claim token env vars (manual in Phase 0).
- **Supervisor:** claims execution, downloads fixture archive, runs runner, streams
  events, submits result, handles signals.
- **Runner:** `FakeRunner` is not used here; worker hosts **OpenCode** after FND-010.
  Fake runner runs inside Rails for fast tests.

### Fixture repository

- Small Git repository template (FND-006), copied into worker tmpfs per execution.
- Trusted content in Phase 0; not the Foundry host repo.

### Model access

OpenCode on the worker only (after FND-010). Feasibility: [phase-0-backlog](phases/phase-0-backlog.md)
FND-009 (Checkpoint A offline, Checkpoint B live with operator approval). Provider
credentials and egress are **unresolved until those checkpoints pass**. A optional
model gateway may be added later; it is **not** required for Phase 0.

## Execution lifecycle and idempotency (authoritative)

Other documents **reference this section** instead of redefining states or transitions.

### Operational phases

| Phase | Owner | Description |
| --- | --- | --- |
| Provisioning | Host operator | `docker compose run --rm` worker |
| Scheduling | Rails + Solid Queue | Create execution, idempotent prepare job |
| Task execution | Fake runner in `app` or OpenCode in worker | Prompt against **trusted fixture** only |
| Monitoring | Rails + heartbeats | Cancellation, deadline, lease |
| Result collection | Rails worker API | Validated terminal payload |
| Destruction | Host `--rm` | Container and tmpfs gone |

### States and transitions

States: `pending`, `running`, `succeeded`, `failed`, `cancelled`, `timed_out`, `lost`.

**Allowed transitions**

| From | To |
| --- | --- |
| `pending` | `running`, `cancelled`, `failed`, `timed_out` |
| `running` | `succeeded`, `failed`, `cancelled`, `timed_out`, `lost` |

Terminal states (`succeeded`, `failed`, `cancelled`, `timed_out`, `lost`) are
**immutable**. One execution = **one attempt**; retries create **new** execution rows.

```mermaid
stateDiagram-v2
  [*] --> pending
  pending --> running: atomic claim
  pending --> cancelled: cancel before claim
  pending --> failed: preparation failed
  pending --> timed_out: unclaimed expiry
  running --> succeeded: accepted result
  running --> failed: accepted result or validation
  running --> cancelled: cancel while running
  running --> timed_out: deadline exceeded
  running --> lost: lease expired
  succeeded --> [*]
  failed --> [*]
  cancelled --> [*]
  timed_out --> [*]
  lost --> [*]
```

`cancellation_requested_at` may be set while `running`; terminal transition still goes
to `cancelled` when rules below apply.

### Precedence (running → terminal)

When multiple conditions apply, Rails resolves in this order:

1. **Already terminal** — reject new conflicting mutations (except identical result replay).
2. **Valid accepted result** — sets terminal status from payload (`succeeded` / `failed`) if authentication, payload, and replay rules pass.
3. **Cancellation** — `pending` → `cancelled` immediately; while `running`, cooperative cancel via heartbeat; sweeper may transition to `cancelled` if policy defines no further valid result window.
4. **Deadline** — `running` → `timed_out` when `now > deadline_at` and not terminal.
5. **Lease expiry** — `running` → `lost` when `now > lease_expires_at` without acceptable heartbeat renewal and not terminal.

Late results after terminal, `timed_out`, or `lost` are **rejected** (conflict response).

### Idempotency contract

Implemented with PostgreSQL row locks / conditional updates (no distributed lock service).

| Situation | Behaviour |
| --- | --- |
| **Atomic claim** | Single `UPDATE … WHERE status = 'pending' AND claim_token_valid` → `running`; issues execution token and lease |
| **Repeated claim (same token, already `running`)** | Idempotent 200 with same execution token if claim already consumed by same worker identity (optional `worker_instance_id`); else 409 |
| **Repeated claim (consumed, terminal)** | 409 Conflict |
| **Duplicate event (same `sequence`, same body hash)** | 200 ack; no duplicate row |
| **Conflicting event (same `sequence`, different body)** | 409 Conflict |
| **Identical authenticated result replay** | 200 ack; no mutation; within **replay window** (below) |
| **Conflicting terminal result** | 409 Conflict |
| **Expired execution credential** | 401 except identical result replay still allowed within replay window after terminal |
| **Expired lease** | Sweeper sets `lost`; heartbeats/results reject unless identical replay of already-stored terminal |
| **Concurrent submissions** | First valid terminal write wins; others 409 |

**Replay window:** ends at `execution_token_expires_at`, plus **five minutes** after the
execution first becomes terminal (for retrying network delivery only). Identical replay
requires matching terminal status, payload digest, and valid execution credential.
Credential expiry defines the hard stop; the five-minute extension applies only after
terminalization.

### Worker API surface

Transport and authentication: FND-008. Operations: `claim`, `heartbeat`, `events`,
`result` under `/api/v1/worker/` (prefix chosen in implementation). Domain rules live in
FND-004 services; baseline ingestion in FND-005.

### Pending execution recovery (REV-004)

| Scenario | Recovery |
| --- | --- |
| Cancel before worker claim | `pending` → `cancelled` |
| Preparation failure | `pending` → `failed`; store error; idempotent prepare job may not promote |
| Enqueue failure | Solid Queue retries; reconciliation job re-enqueues if execution still `pending` |
| Worker startup failure | No claim; execution stays `pending` until unclaimed expiry or cancel |
| Unclaimed execution expiry | `pending` → `timed_out` |
| Claim-token expiry | Claim rejected; operator must refresh token via Rails (new execution or reissue policy in FND-008) |
| App interruption | Transactions rollback; reconciler fixes stuck `pending` / lease |
| Queue interruption | Solid Queue recovery; reconciler for orphaned `pending` |
| Abandoned `pending` | Recurring reconciliation job (Solid Queue recurring task) marks `timed_out` or re-enqueues prepare |

**Preparation jobs** must be **idempotent** (safe to retry; same fixture fingerprint).

### Patches

Untrusted artifacts (FND-012). Never `git apply` in `app` during Phase 0.

## What is decided vs open

| Topic | Status |
| --- | --- |
| Separate worker service, manual provision | **Decided** ([0001](decisions/0001-worker-isolation.md)) |
| Fake runner before OpenCode | **Decided** ([0002](decisions/0002-execution-harness.md)) |
| Lifecycle and idempotency | **Decided** (this doc) |
| Worker API transport | **Decided** shape; **FND-008** implements |
| Compose/network implementation | **Open** — FND-007 |
| Egress to OpenAI from internal worker | **Open** — FND-009 |
| Provider credential storage | **Open** — FND-009 / gateway later |
| Automated worker manager | **Deferred** post Phase 0 |

## Review findings and open questions

Independent review (FND-001) **approved in principle**; documentation corrections
REV-001–REV-011 addressed in this revision.

Open questions (implementation):

- Exact OpenCode NDJSON field mapping (FND-011).
- Approved provider credential mechanism on worker vs egress proxy (FND-009 B).
- Docker Desktop egress probe outcomes (FND-007 mandatory table).

Deferred to tickets (not implemented in FND-001): REV-007 → FND-013; REV-008 →
FND-012; REV-009 → FND-008, FND-011.

## Related documents

- [Roadmap](roadmap.md)
- [Phase 0](phases/phase-0.md)
- [Phase 0 backlog](phases/phase-0-backlog.md)
- [Security](security.md)
- [Testing](testing.md)

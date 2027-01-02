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
  subgraph trusted_app [Trusted app container]
    rails[Rails monolith]
    sq[Solid Queue supervisor]
  end
  subgraph db_svc [PostgreSQL Compose service]
    pg[(PostgreSQL)]
  end
  subgraph restricted [Restricted worker container]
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
| Trusted `app` | People and Rails | Database credentials; dev OpenCode/gh volumes (humans only) | Default Compose network to `db` |
| `db` service | PostgreSQL | Database data at rest | Not attached to worker `execution` network |
| Restricted `worker` | Supervisor + OpenCode | Claim input; execution token; FND-009 B model mechanism when approved | `execution` network to `app`; egress per FND-007/FND-009 |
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
| Provider credential | FND-009 Checkpoint B only | Dedicated **non-production** model access when explicitly approved; never production API keys on worker; no mandatory model gateway in Phase 0 |

Autonomous workers must **never** receive application database credentials, developer
credentials, developer SSH keys, production credentials or production API keys. This
prohibition is **unconditional**. FND-009 Checkpoint B may authorise a dedicated
non-production model access mechanism following explicit approval of its credential
handling, network restrictions and spending controls.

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

### Worker container (`worker` service)

FND-007 provides the restricted container described in [worker.md](worker.md). It runs
fixed demonstration tasks against a controlled test endpoint, and `app` is not attached
to its network. The behaviour below is still planned.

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

### Authentication

Expired, invalid or revoked execution credentials are **always rejected**. There are
**no exceptions** for terminal result replay.

### Replay window

**Identical authenticated terminal-result replays** may be acknowledged without mutation
until the **earlier of**:

- execution credential expiry, or
- five minutes after terminalisation.

The credential must remain **valid** for result acknowledgement only during this period.
After terminalisation it must **not** authorise further execution, heartbeats or state
changes (only identical result acknowledgement while the replay window and valid
credential both apply).

### Concurrent result submissions

Concurrent result submissions are **serialised** with database-level transactional
mechanisms (row lock or equivalent). After serialisation:

- identical valid submissions follow replay rules above;
- conflicting submissions are rejected;
- exactly one terminal outcome is committed;
- no duplicate side effects occur.

### Deadlines and leases (first-time results)

A **first-time** result submission is **rejected** when authoritative server time is at
or beyond the execution **deadline**, whether or not a reconciliation job has already
transitioned the execution to `timed_out`.

A first-time result is also **rejected** when the execution **lease** has expired.

An identical acknowledgement replay of an **already committed** result is not a
first-time submission.

### Cancellation vs result

Cancellation and successful result acceptance are **serialised** against the same
execution state (same transactional boundary as results). If cancellation is durably
accepted first, subsequent success **cannot** replace it. If success is durably
committed first, subsequent cancellation **cannot** replace it. **No** undefined
cancellation grace period applies.

Sweepers may set `timed_out` or `lost` when deadline or lease rules apply; that does not
override the first-time result rejection rules above.

### Idempotency contract (summary)

PostgreSQL transactional updates only (no distributed lock service).

| Situation | Behaviour |
| --- | --- |
| **Atomic claim** | Single conditional `pending` → `running`; issues execution credential and lease |
| **Repeated claim** | Per FND-008; 409 when token consumed and terminal |
| **Duplicate event** (same `sequence`, same body hash) | 200 ack; no duplicate row |
| **Conflicting event** | 409 Conflict |
| **First-time valid result** | Commits terminal state if auth, deadline, lease, and cancellation rules pass |
| **Identical result replay** | 200 ack; no mutation; valid credential + replay window |
| **Conflicting terminal result** | 409 Conflict |
| **Expired / invalid credential** | 401; including replay |
| **Heartbeat / events / non-replay writes after terminal** | Rejected |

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
| Compose/network implementation | **Implemented** in FND-007 — [worker.md](worker.md) |
| Egress to OpenAI from internal worker | **Open** — FND-009 |
| Provider credential storage | **Open** — FND-009 / gateway later |
| Automated worker manager | **Deferred** post Phase 0 |

## Review findings and open questions

The **principal architect approved the general architectural direction** in principle.
The first **independent OpenCode review verdict was CHANGES_REQUIRED**; subsequent
documentation revisions address those findings (including this corrective pass).

Open questions (implementation):

- Exact OpenCode NDJSON field mapping (FND-011).
- Approved provider credential mechanism on worker vs egress proxy (FND-009 B).
- How FND-008 connects the worker to Rails without exposing the rest of `app`.

Deferred to tickets (not implemented in FND-001): REV-007 → FND-013; REV-008 →
FND-012; REV-009 → FND-008, FND-011.

## Related documents

- [Roadmap](roadmap.md)
- [Phase 0](phases/phase-0.md)
- [Phase 0 backlog](phases/phase-0-backlog.md)
- [Security](security.md)
- [Testing](testing.md)

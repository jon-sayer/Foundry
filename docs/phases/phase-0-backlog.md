# Phase 0 development backlog

Tickets **FND-000** through **FND-015**. Responsibility boundaries reflect architectural
review REV-005. Execution lifecycle rules are **not** repeated here—see
`docs/architecture.md` (authoritative).

**FND-007** and **FND-008** have no circular acceptance dependency. Live execution
(FND-014) requires both tickets complete.

## Recommended development stages

Priorities, not strict serial gates. Fake-runner work (0C) can continue without live
provider credentials.

| Stage | Tickets | Focus |
| --- | --- | --- |
| **0A Foundation** | FND-001, FND-002, FND-003 | Docs, Rails, RSpec/RuboCop/Solid Queue |
| **0B Feasibility** | FND-006, FND-007, FND-009 | Fixture, worker image, OpenCode checkpoints A/B |
| **0C Execution engine** | FND-004, FND-005, FND-008 | Models, fake runner + ingestion, worker API |
| **0D Integration** | FND-010, FND-011, FND-012, FND-013 | OpenCode adapter, normalisation, real patch, cancellation |
| **0E Validation** | FND-014, FND-015 | E2E, independent review |

```mermaid
flowchart LR
  subgraph s0A [0A Foundation]
    f001[FND-001]
    f002[FND-002]
    f003[FND-003]
  end
  subgraph s0B [0B Feasibility]
    f006[FND-006]
    f007[FND-007]
    f009[FND-009]
  end
  subgraph s0C [0C Execution engine]
    f004[FND-004]
    f005[FND-005]
    f008[FND-008]
  end
  subgraph s0D [0D Integration]
    f010[FND-010]
    f011[FND-011]
    f012[FND-012]
    f013[FND-013]
  end
  subgraph s0E [0E Validation]
    f014[FND-014]
    f015[FND-015]
  end
  f001 --> f002
  f002 --> f003
  f001 --> f006
  f001 --> f007
  f003 --> f004
  f004 --> f005
  f007 --> f009
  f005 --> f008
  f006 --> f010
  f008 --> f010
  f009 --> f010
  f009 --> f011
  f005 --> f011
  f006 --> f012
  f005 --> f012
  f008 --> f012
  f008 --> f013
  f010 --> f014
  f011 --> f014
  f012 --> f014
  f013 --> f014
  f014 --> f015
```

## FND-000 — Repository and development environment audit

- **Status:** completed
- **Objective:** Establish repository and dev environment baseline before implementation.
- **Dependencies:** None
- **Implementation scope:** Inspection only; audit report.
- **Acceptance criteria:** FND-000 report delivered; no code changes.
- **Required tests:** N/A
- **Out of scope:** Implementation
- **Parallel development:** N/A (done)

## FND-001 — Architecture and worker isolation

- **Status:** completed
- **Objective:** Phase 0 scope, architecture, ADRs, backlog; address independent review.
- **Dependencies:** FND-000
- **Implementation scope:** Documentation only.
- **Acceptance criteria:** REV-001–REV-006 addressed; validation clean; PR opened.
- **Required tests:** Doc review
- **Out of scope:** Rails, Compose changes
- **Parallel development:** N/A

## FND-002 — Rails foundation

- **Status:** completed
- **Objective:** Rails 8 + PostgreSQL; boots in dev container.
- **Dependencies:** FND-001
- **Implementation scope:** `rails new`, `database.yml`, minimal health route.
- **Acceptance criteria:** `bin/rails db:prepare`; server on port 3000.
- **Required tests:** Optional smoke spec in FND-003
- **Out of scope:** Execution domain
- **Parallel development:** With FND-006, FND-007 (0B)

## FND-003 — RSpec, RuboCop and Solid Queue

- **Status:** in_review
- **Objective:** Test/lint toolchain; Solid Queue; minimal CI.
- **Dependencies:** FND-002
- **Implementation scope:** Gems, `bin/jobs` or Puma plugin, GitHub Actions skeleton.
- **Acceptance criteria:** `rspec` and `rubocop` pass; sample job runs.
- **Required tests:** Job spec
- **Out of scope:** Execution models
- **Parallel development:** No

## FND-004 — Execution persistence and lifecycle rules

- **Objective:** Task, Execution, ExecutionEvent; **authoritative lifecycle** from architecture; reconciliation job; shared **event/result ingestion contract** (domain interface).
- **Dependencies:** FND-003
- **Implementation scope:** Migrations, state machine service, idempotent prepare job, recurring reconciler for abandoned `pending`.
- **Acceptance criteria:** All allowed/forbidden transitions per architecture (authoritative lifecycle section); terminal immutability; domain contract for FND-005/FND-008 ingestion.
- **Required tests:** Model and lifecycle service specs (including REV-002 cases at domain level).
- **Out of scope:** HTTP worker transport; OpenCode mapping; real Git patches.
- **Deferred (REV-009):** HTTP-specific duplicate/conflict edge cases—FND-008/FND-011.
- **Parallel development:** No

## FND-005 — Fake execution and baseline shared ingestion

- **Objective:** Deterministic fake runner; **implements** shared ingestion contract (events + terminal result); exercises **real** domain behaviour.
- **Dependencies:** FND-004
- **Implementation scope:** `FakeRunner` job; simulated scenarios (not production OpenCode/git behaviour).
- **Acceptance criteria:** Scenarios in ADR 0002 drive terminal states via **ingestion services**; unknown cost null.
- **Required tests:** Job specs per scenario; distinguish simulated patch payloads vs FND-012.
- **Out of scope:** Worker HTTP; OpenCode normalisation; real `git diff` (FND-012).
- **Parallel development:** Yes—without live credentials

## FND-006 — Disposable fixture repository

- **Objective:** Versioned Git fixture template and tarball packaging.
- **Dependencies:** FND-001
- **Implementation scope:** Fixture tree; pack script; documented SHA.
- **Acceptance criteria:** Valid repo archive for worker tmpfs and FND-012.
- **Required tests:** Archive integrity test
- **Out of scope:** Worker supervisor
- **Parallel development:** Yes (0B with FND-002/007)

## FND-007 — Restricted worker container

- **Status:** in_review
- **Objective:** Worker container isolation; **no** Rails worker API required for acceptance.
- **Dependencies:** FND-001
- **Implementation scope:** Dockerfile.worker; effective mounts and privileges; resource limits; network separation; database isolation; host restrictions; connectivity to a **controlled test endpoint** on `execution` network; tmpfs and `--rm` disposal.
- **Acceptance criteria:** All **FND-007** mandatory rows in ADR 0001 pass (runtime-verified); platform failure = failure.
- **Required tests:** Host-run verification script
- **Out of scope:** Rails worker API routes, worker authentication against Rails (FND-008)
- **Parallel development:** Yes (0B); parallel with FND-008

## FND-008 — Worker API transport and lease enforcement

- **Objective:** Rails worker API connectivity; authentication; authorisation; lease enforcement; surface restriction.
- **Dependencies:** FND-005
- **Implementation scope:** HTTP claim, heartbeat, events, result; delegates to FND-004 lifecycle; implements architecture idempotency (including serialised results, deadlines, replay, cancellation).
- **Acceptance criteria:** FND-008 mandatory rows in ADR 0001; idempotency and precedence per `docs/architecture.md`; identical replay vs conflicting rejection tested separately.
- **Required tests:** Request specs
- **Out of scope:** OpenCode subprocess; NDJSON normalisation (FND-011).
- **Deferred (REV-009):** individual event payload limits; cumulative event size limits; cumulative event count limits; sensitive output handling; log redaction (transport/redaction split with FND-011).
- **Parallel development:** Yes (0C); **not** blocked on FND-007 acceptance

## FND-009 — Headless OpenCode feasibility

- **Objective:** Two checkpoints; stub does **not** prove live integration.
- **Dependencies:** FND-007
- **Implementation scope:** Spike doc + automated checks per checkpoint.
- **Acceptance criteria:**
  - **Checkpoint A (offline):** pinned OpenCode; stub provider; non-interactive; JSON events; explicit `--model`; permission behaviour; errors; process termination; writable temp state; resources; cleanup.
  - **Checkpoint B (live):** operator approval before **first paid** experiment; approved credential handling; verified egress; bounded run; usage/cost when supported; real model; fixture change; cancellation.
- **Required tests:** A in CI without secrets; B opt-in only
- **Out of scope:** Full supervisor adapter (FND-010)
- **Parallel development:** 0B before 0C completes

## FND-010 — OpenCode adapter

- **Objective:** Supervisor runs OpenCode; submits events/results via FND-008.
- **Dependencies:** FND-006, FND-008, FND-009 (Checkpoint A minimum; B before live E2E)
- **Implementation scope:** Supervisor + deliberate child ENV; explicit model flag.
- **Acceptance criteria:** Successful worker run with stored events on fixture.
- **Required tests:** Manual E2E; optional CI with secret
- **Out of scope:** Event normalisation beyond forwarding raw lines (FND-011)
- **Parallel development:** No

## FND-011 — OpenCode event normalisation and usage enrichment

- **Objective:** Map NDJSON to domain events; usage/cost fields; null when unknown.
- **Dependencies:** FND-009, FND-005
- **Implementation scope:** Translator layer; tolerant parsing until schema stable.
- **Acceptance criteria:** Real OpenCode lines persist correctly; no zero-cost fabrication.
- **Required tests:** Fixture files from FND-009 A/B
- **Out of scope:** Patch generation (FND-012)
- **Deferred (REV-009):** session retention and disposal; enrichment-side sensitive output handling (with FND-008 log redaction at transport).
- **Parallel development:** Overlaps FND-010

## FND-012 — Real Git patch collection and validation

- **Objective:** Produce and validate real patch from fixture workspace at result time.
- **Dependencies:** FND-006, FND-005, FND-008
- **Implementation scope:** `git diff` (or bundle); size/digest limits; safe storage.
- **Acceptance criteria:** Matches workspace; oversize rejected; untrusted handling.
- **Required tests:** Specs with real fixture repo
- **Out of scope:** OpenCode mapping
- **Deferred (REV-008):** Advanced patch attack scenarios and policy—this ticket.
- **Parallel development:** With fake runner before FND-010

## FND-013 — Process cancellation, deadlines and cleanup

- **Objective:** Supervisor signal handling; deadline precedence; hung container runbook.
- **Dependencies:** FND-008
- **Implementation scope:** Heartbeat cancel flag; `TERM`/`KILL`; Rails sweepers per architecture precedence.
- **Acceptance criteria:** `cancelled`, `timed_out`, `lost` paths tested; cleanup documented.
- **Required tests:** Job + integration specs with fake/harness doubles
- **Out of scope:** E2E OpenCode (FND-014)
- **Deferred (REV-007):** Full production-grade termination guarantees—this ticket.
- **Parallel development:** Yes with FND-012 on fake path

## FND-014 — End-to-end validation

- **Objective:** Documented E2E on fixture through OpenCode worker (Checkpoint B satisfied).
- **Dependencies:** FND-007, FND-010, FND-011, FND-012, FND-013
- **Implementation scope:** Runbook; optional tagged spec.
- **Acceptance criteria:** Runbook executed; evidence stored.
- **Required tests:** `:opencode_live` optional
- **Out of scope:** Phase 1 features
- **Parallel development:** No

## FND-015 — Independent architecture review

- **Objective:** Review implementation against architecture; triage findings.
- **Dependencies:** FND-014
- **Implementation scope:** Checklist review
- **Acceptance criteria:** Findings tracked
- **Required tests:** N/A
- **Out of scope:** New scope
- **Parallel development:** Checkpoint after FND-009 recommended

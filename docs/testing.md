# Testing

Foundry uses **RSpec** for automated tests and **RuboCop** for style (from FND-003).
This document describes the Phase 0 testing strategy, including fake execution and
worker integration.

The development database user can create the separate test database Rails will need.
Use explicit `database.yml` entries per environment—not `DATABASE_URL` alone—so tests
never hit the development database (see `docs/development.md`).

## Test layers

| Layer | What | Runs in |
| --- | --- | --- |
| Unit | Models, services, state machine, ingestion | `app` container, test DB |
| Request | Worker API claim/heartbeat/events/result | `app` container |
| Job | Solid Queue jobs (fake runner, sweepers) | `app` container; inline adapter in test |
| Contract | Fake runner scenarios (decision 0002) | `app` container |
| Worker isolation | Network/FS/env checks | **Host** Mac terminal (FND-007 script) |
| OpenCode headless | NDJSON, cancellation | Worker image; **opt-in** only (FND-009) |
| End-to-end | Task → worker → OpenCode → patch | Manual runbook FND-014; optional tagged spec |

## Fake execution testing

The fake runner (FND-005) is the default harness in CI:

- No paid model calls; no OpenCode required for most specs.
- Scenarios: success, empty patch, failure, timeout, cancellation, malformed event,
  duplicate sequence, oversize patch.
- Assert terminal `Execution` status and ordered `ExecutionEvent` rows.
- Assert **cost** is `null` when unknown—not `0`.

Fake runner must exercise **baseline shared ingestion** (FND-005) so tests hit the same
domain path later used by the worker API (FND-008). OpenCode normalisation (FND-011) is
tested separately. Simulated fake scenarios are not substitutes for FND-012 patch
validation or FND-013 process cancellation tests.

## Worker and container tests

**FND-007** isolation verification runs from the **host** (container, network, DB
isolation, controlled test endpoint—**not** the Rails worker API). **FND-008** request
specs verify worker API connectivity, authentication, and inaccessible unintended
surfaces. Mandatory rows in
[0001-worker-isolation.md](decisions/0001-worker-isolation.md) must pass per ticket;
live execution requires both tickets complete.

## OpenCode feasibility (FND-009)

- **Checkpoint A (offline):** stub provider; mandatory for adapter design; runs in CI without secrets.
- **Checkpoint B (live):** requires operator approval before first paid call; approved credential + egress; not assumed in default CI.
- Mark live specs `:opencode_live`; explicit `--model`; unknown cost null.
- Stub model success does **not** prove live provider integration.

## Fixtures

- Git fixture repository (FND-006) used in patch specs and E2E.
- FactoryBot or fixtures for `Task` and `Execution` records.

## Coverage expectations (Phase 0)

- State machine and worker API: high coverage.
- UI: minimal smoke only.
- No coverage target percentage gate until stable.

## Agent-generated code

Phase 0 agent output is confined to **fixture repos** inside workers. Foundry CI does not
apply agent patches to itself. Future phases will add review gates before merge.

## References

- [Phase 0 acceptance](phases/phase-0.md)
- [Architecture](architecture.md)
- [Decision 0002](decisions/0002-execution-harness.md)

# Testing

Foundry uses **RSpec** for automated tests and **RuboCop** for style. This document covers
the checks that exist now, then the Phase 0 testing strategy, including fake execution and
worker integration.

## Running the checks

Run these inside the dev container. `bin/setup --skip-server` prepares everything they
need.

| Check | Command |
| --- | --- |
| Everything below | `bin/ci` |
| All specs | `bundle exec rspec` |
| One file, or one example | `bundle exec rspec spec/requests/health_check_spec.rb:4` |
| Repeat a random order | `bundle exec rspec --seed 1234` |
| Ruby style | `bin/rubocop` (`-a` fixes safe offences) |
| Code security | `bin/brakeman` |
| Gem vulnerabilities | `bin/bundler-audit check --update` |
| Autoloading | `bin/rails zeitwerk:check` |
| Tailwind CSS build | `bin/rails tailwindcss:build` |
| Real background job | `bin/rails queue:smoke_test` |

`bin/ci` runs the steps in `config/ci.rb`. It starts with `bin/setup`, which clears `log/`
and `tmp/`. GitHub Actions runs the same checks from `.github/workflows/ci.yml` on pull
requests to `main` and pushes to `main`, with its own PostgreSQL and no secrets. Change
both files together.

`bin/brakeman` also fails when a newer Brakeman exists. Run `bundle update brakeman`.

## Test databases

Specs run only against `foundry_test`. `spec/rails_helper.rb` stops before touching any
database if `RAILS_ENV` is not `test`, and `config/database.yml` refuses `DATABASE_URL`
and its variants. Each example runs in a transaction that is rolled back.

`spec/configuration/` checks the database settings, including the regression tests for
REV-002-001 (production fallbacks) and REV-003-001 (URL overrides). They use synthetic
values and never connect to another server.

## Real and simulated background jobs

| Check | Queue |
| --- | --- |
| `bundle exec rspec` | Active Job test adapter. Nothing reaches Solid Queue. |
| `bin/rails queue:smoke_test` | Solid Queue, in `foundry_development_queue`, with a separate worker process |

The smoke test enqueues one job on its own queue, reads it back from the database, starts
`bin/jobs`, and waits up to 30 seconds for the job to finish in the other process. It then
removes the job and stops the worker. It refuses to run outside development.

## Test layers

| Layer | What | Runs in |
| --- | --- | --- |
| Unit | Models, services, state machine, ingestion | `app` container, test DB |
| Request | Worker API claim/heartbeat/events/result | `app` container |
| Job | Solid Queue jobs (fake runner, sweepers) | `app` container; Active Job test adapter |
| Contract | Fake runner scenarios (decision 0002) | `app` container |
| Worker isolation | Network/FS/env checks | **Host** Mac terminal (`script/verify-worker`) |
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

`script/verify-worker` verifies worker isolation from the **host** against a controlled
test endpoint. See [worker.md](worker.md#verification). `spec/worker/` covers its rules
and the worker entrypoint without Docker, so `bin/ci` does not prove isolation. **FND-008** request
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

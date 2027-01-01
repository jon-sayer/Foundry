# 0002: Deterministic fake runner before OpenCode integration

**Status:** Accepted
**Date:** 2026-01-01 (FND-001; repository bootstrap 2026-12-31 per `e042a36`)
**Deciders:** Foundry engineering (FND-001)

## Context

Phase 0 must prove Rails can orchestrate executions end to end: persistence, background
jobs, status transitions, events, patch collection, cancellation, timeouts, and cleanup.
OpenCode integration depends on provider credentials, headless behaviour, JSON event
streams, and a restricted worker image—all of which can block progress if tackled first.

The platform should treat AI agents as **replaceable execution components** while Rails
owns deterministic orchestration.

## Decision

Introduce a **deterministic fake execution runner** as the first harness implementation.
It runs **in-process** in the Rails app via Solid Queue. **Baseline shared ingestion**
(domain services introduced in FND-004/FND-005) records events and results from the fake
runner; FND-008 adds HTTP transport; FND-011 adds OpenCode normalisation only.

OpenCode is the **second** runner (FND-010), after fake runner tests (FND-005), worker
API (FND-008), and feasibility spike (FND-009).

No generic plugin framework in Phase 0—only a small `run(execution)` contract.

## Runner contract

| Responsibility | Fake | OpenCode (later) |
| --- | --- | --- |
| Read task + fixture metadata | Yes | Yes |
| Emit ordered events | Synthetic | NDJSON from CLI |
| Produce patch artifact | Simulated deterministic payload in fake scenarios | Real `git diff` in FND-012 / worker |
| Terminal status | Yes | Yes |
| Model / cost | Optional; cost may be null | From stats when present; else null |
| Cancellation | Poll DB flag | Supervisor kills process |

## Fake scenarios (FND-005)

Success with patch; success empty; failure; timeout; cancellation; malformed event;
duplicate sequence; oversized patch.

## Alternatives considered

OpenCode-only (blocks CI); plugin registry (over-engineered); VCR sessions (heavy).

## Consequences

Fast progress on FND-004–008 without paid models; schema risk mitigated by FND-009/011.

## References

- [0001-worker-isolation.md](0001-worker-isolation.md)
- `docs/testing.md`

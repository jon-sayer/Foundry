# Phase 0: Technical feasibility

Phase 0 proves that Foundry can accept a development task, orchestrate an execution,
run code in isolation (fake runner, then OpenCode on a disposable worker), collect
structured events and Git changes, and handle success, failure, cancellation, timeout,
and cleanup.

**Status:** Architecture and backlog defined (FND-001). Rails application foundation
(FND-002), tests, CI and background jobs (FND-003) in place; restricted worker
container (FND-007) in review; no execution features yet.

## Objectives

1. Rails 8 monolith with PostgreSQL and Solid Queue.
2. Persist tasks, executions, events, and results with explicit status transitions.
3. Deterministic fake executions in the trusted app.
4. At least one verified end-to-end OpenCode worker run on a fixture repository.
5. Worker isolation verification recorded.

## Acceptance criteria

See the table in this document and [phase-0-backlog.md](phase-0-backlog.md).

| Criterion | Tickets |
| --- | --- |
| Working Rails application | FND-002 |
| PostgreSQL connectivity | FND-002, FND-003 |
| Automated testing | FND-003 |
| Solid Queue background execution | FND-003, FND-004 |
| Persisted execution records | FND-004 |
| Status transitions | FND-004, FND-005 |
| Deterministic fake execution | FND-005 |
| Disposable worker execution | FND-007, FND-008, FND-014 |
| Disposable fixture repositories | FND-006 |
| Headless OpenCode | FND-009, FND-010 |
| Structured execution events | FND-005, FND-011 |
| Git change collection | FND-012 |
| Success / failure handling | FND-005, FND-014 |
| Cancellation | FND-013 |
| Timeout handling | FND-013 |
| Worker cleanup | FND-007, FND-013 |
| Usage where supported | FND-010, FND-011 |
| Isolation verification | FND-007 |
| Identical authenticated result replay (within architecture replay window) | FND-004, FND-008 |
| Conflicting duplicate / stale result rejection | FND-004, FND-008 |
| Unknown cost not zero | FND-011 |

## Non-goals

Full dashboard; production deploy; concurrent agents at scale; PR automation; vector DB /
long-term memory; self-improvement; autonomous merge; commercial features; hostile
untrusted repo inputs; Rails-controlled Docker socket.

## Completion

All acceptance criteria evidenced; FND-014 runbook completed; FND-015 review triaged.

## Execution lifecycle

States, transitions, idempotency, recovery, and precedence are defined only in
[architecture.md](../architecture.md#execution-lifecycle-and-idempotency-authoritative).

## References

- [Architecture](../architecture.md)
- [Backlog](phase-0-backlog.md)

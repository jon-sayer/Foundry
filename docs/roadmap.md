# Roadmap

Foundry delivery is organized in phases. Detailed acceptance criteria for the current
phase live in `docs/phases/`.

## Current position

**Phase 0 (technical feasibility)** — architecture and backlog established (FND-001).
Next implementation step: **FND-002 Rails foundation**.

Repository has a development environment and remote on GitHub; no Rails application yet.

## Phase overview

| Phase | Goal | Status |
| --- | --- | --- |
| **0** | Prove orchestration, fake runner, isolated OpenCode worker, E2E on fixture | In progress (docs) |
| **1** | Managed Forge workflows: tasks from real repo, review UX, basic GitHub integration | Planned |
| **2** | Multiple executions, worker manager automation, stronger sandbox options | Planned |
| **3** | Deploy pipelines, production hardening, cost controls | Planned |
| **4+** | Learning from outcomes, broader autonomy with governance | Planned |

Phase boundaries will be refined after Phase 0 retrospective (FND-015).

## Phase 0 entry point

- [phase-0.md](phases/phase-0.md) — objectives, acceptance, non-goals
- [phase-0-backlog.md](phases/phase-0-backlog.md) — tickets FND-000–FND-015

## Principles (carry forward)

- Rails orchestrates; harnesses and providers are replaceable.
- Security decisions recorded in `docs/decisions/`.
- No infrastructure additions without a decision record (see `AGENTS.md`).

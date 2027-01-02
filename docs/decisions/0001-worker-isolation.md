# 0001: Restricted Compose worker for autonomous execution

**Status:** Accepted
**Date:** 2027-01-01
**History:** repository bootstrap 2026-12-31 (`e042a36`)
**Deciders:** Foundry engineering (FND-001)
**Amended:** 2027-01-02, FND-007 implementation review (see below)

## Context

Foundry will run coding agents that can execute shell commands, read and modify files,
and call external model APIs. The development container (`app`) is a trusted environment
for people: it mounts the repository, shares developer Git and SSH credentials when
Cursor is attached, holds database superuser access, and stores OpenCode and GitHub
sign-ins in persistent volumes.

The FND-000 audit confirmed that `app` has no Docker socket, is not privileged, and
cannot provision nested sandboxes (`unshare -Ur` fails). Autonomous workers must not
run inside `app`.

Phase 0 must demonstrate disposable worker execution against fixture repositories while
keeping deterministic orchestration in Rails. We need a decision that is implementable
with Docker Compose without giving the Rails process Docker daemon access.

## Decision

Use a **separate restricted `worker` Compose service** for autonomous task execution.
Each execution runs in a **new disposable container** started manually from the trusted
host, for example:

```bash
docker compose run --rm --no-deps worker …
```

The Rails application **never** invokes the Docker API or CLI. A trusted operator (or a
future trusted worker manager on the host) provisions and destroys worker containers.

Workers communicate with Rails only over a **dedicated internal network** (`execution`)
that connects `app` and `worker`. The `db` service is **not** attached to that network.
Workers receive **short-lived execution credentials** issued by Rails at claim time, not
application database passwords or developer authentication volumes.

Phase 0 uses **trusted disposable fixture repositories** copied into worker tmpfs.
Host repository bind mounts and production credentials are forbidden on the worker.

### FND-007 amendments

- `app` stays off the `execution` network in FND-007. The worker reaches only a
  controlled test endpoint. FND-008 decides how Rails is connected and owns the worker
  API restrictions.
- Workspace storage limits are mandatory.
- Routine verification reads effective limits from Docker and the kernel. Load and
  exhaustion tests are opt-in. The positive control for PostgreSQL runs from a stand-in
  for `app` in a disposable project.
- Trusted fixtures remain the only approved scope. See [worker.md](../worker.md).

## Alternatives considered

| Alternative | Why not chosen for Phase 0 |
| --- | --- |
| Run OpenCode inside `app` | Shares DB credentials, developer sign-ins, repo mount, and SSH agent with agent code. Fails the trust boundary. |
| Mount Docker socket into `app` or worker | Lets holder create arbitrary containers, often equivalent to host control. Prohibited by `AGENTS.md` and `docs/security.md`. |
| Docker-in-Docker / privileged worker | Requires privileged mode or nested daemon; conflicts with security expectations. |
| Socket proxy (limited Docker API) | High risk if misconfigured; premature before execution loop exists. |
| Host-only process sandbox | `unshare` unavailable in `app`; poor network isolation without extra design. |
| Remote sandbox / VM per job | Deferred until API contract is proven. |
| Worker as profile in `app` only | Does not separate credentials and mounts without equivalent restrictions. |

## Consequences

### Positive

- Clear trust boundary between orchestration and execution.
- Rails development without Docker CLI in `app`.
- Natural disposability via `compose run --rm`.

### Negative

- Manual provisioning in Phase 0.
- Rails cannot kill hung workers alone.
- Egress control needs more than `internal` networks alone.

## Worker isolation verification (REV-003)

Design targets for **FND-007**—not current `compose.yaml`. Distinguish **configured**
controls (Compose file) from **verified** runtime behaviour (inspection and probes).

| Control | Class | Verification (runtime; not config-only) |
| --- | --- | --- |
| Effective container mounts | **Mandatory** | `docker inspect` mount list; assert no repo, socket, dev volumes, no `PG*` secrets paths |
| Runtime privileges | **Mandatory** | `Privileged=false`, `CapDrop=ALL` or equivalent; effective caps via inspect |
| Effective user and capabilities | **Mandatory** | `docker exec` `id`; not UID 0; caps match policy |
| Read-only root filesystem | **Mandatory** | Write probe to `/etc` fails; `docker inspect .HostConfig.ReadonlyRootfs` true |
| Temporary writable storage | **Mandatory** | Workspace on tmpfs; `findmnt`; gone after `--rm` |
| Developer credentials absent | **Mandatory** | No gh/opencode volumes; env scan for tokens; no host `.gitconfig` bind |
| SSH agent access | **Mandatory** | `SSH_AUTH_SOCK` unset; no agent socket mount |
| PostgreSQL network isolation | **Mandatory** | TCP connect to `db:5432` and DB IP **fails** from worker; **succeeds** from `app` |
| Host network access | **Mandatory** | Document probe results to representative host endpoints; failures are not assumed from DNS alone |
| Controlled test endpoint connectivity | **Mandatory** (FND-007) | Worker reaches a **controlled test HTTP endpoint** on the `execution` network (stub server or health target—not the final Rails worker API) |
| Outbound network restrictions | **Mandatory** | Egress probe matrix recorded; platform failure = failure; unverified mandatory = **not pass** |
| CPU limits | **Mandatory** | Docker and cgroup CPU quota match; load test opt-in |
| Memory limits | **Mandatory** | Docker and cgroup memory limit match; OOM test opt-in |
| Process limits | **Mandatory** | Docker and cgroup PID limit match; bounded exhaustion test opt-in |
| Workspace size limits | **Mandatory** | Kernel-reported tmpfs sizes match the limits |
| Container destruction | **Mandatory** | After exit, container absent with `--rm`; abnormal exit tested |
| Temporary data disposal | **Mandatory** | No named volumes with workspace data post-run |

Superficial checks alone (for example “DNS failed”) are **insufficient** for mandatory
rows. **FND-007** acceptance requires all **FND-007** mandatory rows above pass on the
target platform. **FND-008** separately verifies live Rails worker API connectivity,
authentication, authorisation, and that unintended application surfaces remain
inaccessible. Live execution requires **both** tickets complete; neither ticket’s
acceptance depends on the other being implemented first.

### Worker API verification (FND-008)

| Control | Class | Verification |
| --- | --- | --- |
| Rails worker API connectivity | **Mandatory** | Worker reaches implemented claim/heartbeat/events/result routes on `execution` network |
| Worker authentication and authorisation | **Mandatory** | Invalid or expired credentials rejected per architecture |
| Unintended Rails surfaces | **Mandatory** | Worker cannot reach database, admin, or non-worker routes |
| Restricted application surface | **Mandatory** | Only documented worker API paths succeed |

### Termination

Supervisor sends `TERM`/`KILL` to runner on cancel or deadline; entrypoint enforces max runtime; Rails updates state only.

### Data left after worker exits

Ephemeral: tmpfs. Retained: Rails records, patches, images, provider-side logs.

## Limitations

1. **`internal` networks** do not guarantee full outbound restriction on all Docker hosts.
2. **Ordinary containers** are insufficient for hostile code; fixtures are trusted in Phase 0.
3. **Manual** worker start until a host worker manager exists.

## Future migration path

Host worker manager, then optional VM or sandbox backends, then a model gateway holding provider keys.

## Related decisions

- [0002-execution-harness.md](0002-execution-harness.md)

## References

- `docs/architecture.md`
- `docs/security.md`

# Restricted worker

The `worker` Compose service is a disposable container for one bounded task. It
implements the isolation in [decision 0001](decisions/0001-worker-isolation.md). It runs
only fixed demonstration tasks: there is no Git, OpenCode, fixture loading or Rails
worker API yet.

Only approved, trusted synthetic fixtures are in scope. These are ordinary containers on
a shared kernel, and passing verification does not make them suitable for arbitrary or
hostile code.

## Host operator responsibilities

The operator runs every Docker command from a trusted terminal on the host. Rails and
the `app` dev container have no Docker access and cannot start or stop workers.

- Review changes to `compose.yaml`, `worker/` and `script/` before running them. Code in
  `app` can edit those files.
- Start workers only with the command below. Flags such as `--user`, `-v`, `--cap-add`,
  `-e` or `-p`, and a local `compose.override.yaml`, can remove the protections.
- Never pass credentials to the worker.
- Keep Docker Desktop current, and rerun verification after upgrading it or changing the
  worker.
- Remove any worker that outlives its deadline.

## Running a worker

```bash
docker compose build worker
docker compose run --rm --no-deps -T worker                      # self-check
docker compose run --rm --no-deps -T worker --deadline 5 hold    # times out

docker compose --profile worker-test up -d worker-stub
docker compose run --rm --no-deps -T worker endpoint
docker compose --profile worker-test rm -sf worker-stub
```

The `worker` and `worker-test` profiles keep both services out of `docker compose up`
and Dev Container startup. Naming `worker` in `run` enables it for that command.

| Task | Behaviour |
| --- | --- |
| `self-check` | Default. Confirms the main restrictions, then checks the workspace |
| `endpoint` | Fetches the stub endpoint and checks its identity |
| `workspace` | Requires an empty `/workspace`, writes a marker and reads it back |
| `fail` | Fails on purpose |
| `hold [SECONDS]` | Waits, for inspection and lifecycle tests |
| `hang` | Waits and ignores TERM, to test forced termination |

| Exit | Meaning |
| --- | --- |
| 0 | Success |
| 1 | Task error |
| 3 | Deliberate failure |
| 64 | Invalid task or arguments |
| 124 | Deadline reached |
| 130 / 143 | Stopped by INT / TERM |
| 137 | Killed |

The deadline is 60 seconds by default and at most 300. When it passes, or the worker is
stopped, the task gets TERM and then KILL after 2 seconds.

## Restrictions

| Control | Setting |
| --- | --- |
| Image | `ruby:3.4.13-slim-trixie`, pinned by digest, ARM64 and AMD64. Build context is `worker/` only |
| User | `worker`, UID and GID 10001, no setuid files |
| Privileges | All capabilities dropped, `no-new-privileges`, default seccomp |
| Filesystem | Read-only root. No volumes or bind mounts |
| CPU / memory / processes | 2 CPUs, 2 GiB, no swap, 256 processes |
| `/workspace`, `/home/worker`, `/tmp` | tmpfs, 256 MiB and 65,536 inodes each |
| `/dev/shm` | 64 MiB |
| Mount flags | `nosuid,nodev,noexec` on all temporary storage |
| Logs | At most two 1 MiB files, deleted with the container |

Temporary storage counts toward the 2 GiB memory limit. Its limits are mandatory.

## Network

```mermaid
flowchart LR
  subgraph defaultNet [default network]
    app[app] -->|5432| db[(db)]
  end
  subgraph execNet ["execution: internal, isolated gateway"]
    worker[worker] -->|"HTTP 8080"| stub[worker-stub]
  end
  worker -.->|blocked| defaultNet
  worker -.->|blocked| outside[Host and external networks]
```

`execution` is an internal bridge with `gateway_mode_ipv4: isolated` and no IPv6. It has
no default route and no host address on the bridge. Only `worker` and `worker-stub` join
it. `app` and `db` stay off it in FND-007, because attaching `app` would expose every
port listening in the dev container. There is no outbound access.

## Verification

```bash
script/verify-worker                                   # routine checks, under a minute
script/verify-worker --external-target example.com:443 # adds an authorised live probe
script/verify-worker --stress                          # adds exhaustion tests
```

Run it on the host. It needs Docker and Ruby 2.6 or later, which macOS includes.

- It accepts only a local Docker socket and ignores `.env`, override files and inherited
  `COMPOSE_*` variables.
- It reviews the rendered Compose configuration first and stops on anything unexpected.
- It then starts a uniquely named `foundry-verify-*` project with the reviewed worker,
  stub and network, a throwaway PostgreSQL held in memory, and stand-ins for `app` and
  other services. The real `app`, the checkout and developer volumes are never used.
- Each blocked connection is tried by IP address and must succeed from a control
  container. A refused connection fails. A failed control or a DNS-only failure is
  unverified.
- Resource limits are read from Docker and from the kernel's cgroup files. `--stress`
  adds bounded exhaustion tests, which then count as mandatory.
- By default nothing outside this machine is contacted. Egress is judged from the
  kernel routing table and an owned target on a separate network. `--external-target`
  adds a mandatory live TCP and DNS probe to a host you choose.

Each check is `PASS`, `FAIL` or `UNVERIFIED`. The script exits 0 only when every
mandatory check passes, 1 on a failure and 2 when one is unverified. The JSON report in
`.agent-artifacts/worker-verification/`, which Git ignores, is the evidence. Its
`controls_verdict` leaves out the runtime version check; `verdict` includes it.

`spec/worker/` tests the evaluation rules and the entrypoint without Docker.

### Runtime versions

Acceptance needs a maintained engine with the relevant runc fixes. As reviewed on
2 January 2027 that is Docker Engine 29, runc 1.4.4+, 1.5.3+ or 1.6.0+ (fixing
CVE-2025-31133, CVE-2025-52565, CVE-2025-52881 and CVE-2026-119101), and Docker Desktop
4.78 or later. CVE-2026-151720 is excluded because its advisory says Docker is not
affected. Older versions fail and unreviewed newer lines are unverified. The baseline in
`script/worker_verification/checks.rb` ages, so confirm it against the
[Moby maintenance table](https://github.com/moby/moby/blob/master/project/BRANCHES-AND-TAGS.md),
[runc advisories](https://github.com/opencontainers/runc/security/advisories) and
[Docker Desktop support policy](https://docs.docker.com/desktop/troubleshoot-and-support/faqs/releases/).

## Cleanup

`--rm` removes the container after any exit, and temporary storage disappears when the
container stops. The `execution` network and the image remain for reuse. The verifier
removes only resources labelled with its own project name and its own image tag. If it
is force-killed, find leftovers with `docker ps -a --filter name=foundry-verify-` and
remove that project's resources by name.

## Known limitations

- A task runs as the same user as the entrypoint, so it could interfere with the
  deadline. Full termination handling is FND-013.
- Docker does not filter ports within `execution`. Any member exposes all its listeners.
- `noexec` is hardening only. Interpreters can still run scripts from temporary storage.
- Without `--external-target`, live internet egress and external DNS forwarding are not
  observed directly.
- Services inside the Docker Desktop VM are sampled, not exhaustively tested.
- Verified on Docker Desktop for Apple Silicon only. Native Linux and AMD64 are untested.
- `docker compose --profile worker up` leaves a stopped container behind.
- If the Docker client is killed during a foreground run, the container may remain until
  its deadline.

## Future integration

- **FND-008** owns the Rails worker API, authentication and route restrictions. Before
  connecting Rails it must choose a narrow path, such as a filtering proxy or a separate
  listener, and update the verifier's network rules.
- **FND-009** adds Git, pinned OpenCode and any other tools it proves necessary. It
  should measure resources, revisit `noexec` and the deadline, and rerun verification.
  A stub provider can join `execution`. Approved model access for Checkpoint B needs a
  separate restricted egress path.
- Fixtures from FND-006 are expected to arrive as an archive copied into `/workspace`.

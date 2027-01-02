# Security

This document describes Foundry's security model for the development environment and the
agreed Phase 0 execution boundaries. See `docs/architecture.md` and
`docs/decisions/0001-worker-isolation.md` for component detail.

## Development environment

- Commands run as the non-root user `dev`. There is no `sudo`, and
  `no-new-privileges` is set on the `app` container.
- Containers are not privileged, and the Docker socket is not mounted.
- Only the repository is mounted from the host, never the home directory.
- No ports are published by Compose. PostgreSQL is reachable only on the Compose
  network. Cursor forwards port 3000 while attached.
- Downloaded OpenCode and GitHub CLI signing files are checked against published
  SHA-256 digests.

## Credentials

- PostgreSQL credentials in `compose.yaml` and `.env.example` are public,
  development-only values. Never use them anywhere else.
- `.env` files, private keys and Rails keys are ignored by Git and excluded from the
  Docker build context.
- OpenCode and GitHub CLI sign-ins are stored unencrypted in this project's Docker
  volumes. Anyone with access to Docker on the Mac can read them.
- `opencode auth export` prints secrets. Do not run it in shared or recorded sessions.

### What Cursor shares with the container

Cursor's Dev Containers extension has its own behaviour, separate from this
repository's configuration. By default it copies the host `.gitconfig`, shares Git
credentials, and forwards the SSH and GPG agents. Code in the container can use that
access while Cursor is attached. To reduce it, change these in Cursor's user settings:

- `dev.containers.copyGitConfig`
- `dev.containers.enableSSHAgentForwarding`
- `dev.containers.enableGPGAgentForwarding`

## Trust zones

| Zone | Use | Agent code? |
| --- | --- | --- |
| `app` dev container | Human development, Rails, Solid Queue | No autonomous agents |
| `db` Compose service | PostgreSQL (reachable from `app`, not from worker) | No |
| `worker` container | Disposable execution (OpenCode) | Yes—untrusted |
| Host | Docker CLI, starting workers | Trusted operator |

Autonomous coding agents **must not** run inside `app`. Phase 0 fixture repositories are
**trusted** content; ordinary Docker isolation is **not** treated as sufficient against
fully hostile code.

## Autonomous workers (agreed Phase 0)

[worker.md](worker.md) describes the implemented container, its verification and its
limits. In FND-007 `app` is not attached to the `execution` network, and the worker
reaches only a controlled test endpoint. FND-008 owns the worker API restrictions.

Decision [0001-worker-isolation.md](decisions/0001-worker-isolation.md): separate
`worker` service, one execution per `docker compose run --rm`, no Docker socket in Rails
or worker, no host repo bind mount, no `db` network route, no developer `gh` / OpenCode
volumes or SSH agent on the worker.

**Compose `internal` networks** reduce default outbound NAT but do **not** replace an
egress firewall. `script/verify-worker` records probe results; do not assume complete
egress blocking on Docker Desktop.

Rails **cannot** terminate worker containers; supervisors and host operators handle hung
processes.

## Worker API credentials

Lifecycle, idempotency, and replay rules: **`docs/architecture.md`** (authoritative).

- **Claim credentials:** single-use, short-lived; supervisor presents once at claim.
- **Execution credentials:** issued to supervisor at claim; scoped to one execution;
  required for heartbeat, events, and result until terminalisation (see architecture
  replay rules).

Autonomous workers must never receive application database credentials, developer
credentials, developer SSH keys, production credentials or production API keys. This
prohibition is unconditional.

FND-009 Checkpoint B may authorise a dedicated non-production model access mechanism
following explicit approval of its credential handling, network restrictions and spending
controls.

## Untrusted artifacts

Execution **patches**, **logs**, and **event payloads** are untrusted input:

- Enforce maximum sizes; reject oversize bodies.
- Do not apply patches to the Foundry repository in Phase 0.
- Escape when rendering in HTML; treat as data, not instructions.

## Model provider authentication

Phase 0 targets OpenAI via OpenCode on the worker. Provider access is **unresolved**
until FND-009 Checkpoint B. The unconditional worker credential prohibition above
still applies; Checkpoint B is the only documented path to a **dedicated non-production
model access mechanism** on the worker after explicit approval of credential handling,
network restrictions and spending controls.

- No provider credential is assumed in the repository or images.
- **Do not** assume a ChatGPT subscription supports unattended production workloads.
- **Do not** auto-select free models; unknown cost is stored as null, not zero.
- A optional model gateway may be added later; it is not required in Phase 0.

## Host and developer credential hygiene

- Remove non-standard secrets from host `.gitconfig` (for example `user.password`); Cursor
  copies gitconfig into the container by default.
- `app` retains OpenCode and GitHub CLI sign-ins in Docker volumes; workers must not
  mount those volumes.
- Never commit, log, or print tokens, API keys, or claim secrets.

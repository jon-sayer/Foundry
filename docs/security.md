# Security

This document will hold Foundry's security model: threat model, credential handling,
agent isolation and access control. Only the development environment is covered so far.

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

## Autonomous workers

The dev container is trusted and is not a sandbox. Autonomous coding workers will need
a separate environment with stricter isolation. That design has not started.

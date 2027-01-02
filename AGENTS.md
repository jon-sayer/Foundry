# Foundry agent instructions

Minimal guidance for coding agents. See `docs/architecture.md` and `docs/phases/`
for system design and Phase 0 scope.

## Purpose

Foundry is an autonomous software engineering platform. It will manage repositories,
plan work, run coding agents, review and test their output, and manage delivery. The
first application it will manage is Forge.

## Current phase

**Phase 0 (technical feasibility)** — architecture and backlog are documented in
`docs/phases/phase-0.md` and `docs/decisions/`. The development environment and a Rails
application foundation exist, with a restricted worker container that runs only
demonstration tasks; no product features do. Do not implement features unless a
task asks for it, and do not describe planned functionality as if it exists.

## Technology stack

- Available now: Ruby 3.4, Rails 8.1, Hotwire (Turbo, Stimulus), import maps, Tailwind
  CSS, Solid Queue, RSpec, RuboCop, PostgreSQL 17, GitHub CLI, OpenCode 2, Docker
  Compose.
- Do not add Redis, Sidekiq, Kubernetes, Python services or other infrastructure
  without an agreed decision in `docs/decisions/`.

## Development commands

Run inside the dev container, from `/workspaces/foundry`:

```bash
psql                        # development database
bin/setup --skip-server     # install gems, prepare databases
bin/dev                     # start Rails, the Tailwind watcher and Solid Queue
bin/ci                      # run every check; do this before opening a pull request
bundle exec rspec           # tests; add a path to run one file
bin/rubocop                 # lint
```

Run on the host:

```bash
docker compose up -d
docker compose exec app bash
docker compose ps
script/verify-worker        # verify worker isolation; see docs/worker.md
```

See `docs/testing.md` for what each check covers.

## Engineering conventions

- Follow `.editorconfig`: UTF-8, LF, two-space Ruby indentation, final newline.
- Manage gems through the Gemfile. Do not install application gems individually.
- Change tooling in `.devcontainer/Dockerfile`, not by hand in a running container.
- Keep changes small and focused, and update documentation with the change.
- Record significant decisions in `docs/decisions/`.

## Security expectations

- Never commit, print or log credentials, tokens or keys.
- Never put secrets in Docker images, Compose files or `.env.example`.
- Never mount the Docker socket or the host home directory, or use privileged
  containers.
- Never use production credentials or data in development.
- The dev container is a trusted environment for people. It is not a sandbox for
  autonomous workers, which will need separate, stricter isolation.

See `docs/security.md`.

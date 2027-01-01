# Foundry

Foundry is an autonomous software engineering platform. It is intended to manage
multiple repositories, plan development tasks, run coding agents, review and test
their output, open pull requests, manage deployments and learn from past results.

The first application it will manage is Forge. Foundry should eventually be able to
contribute to its own development.

## Status

**Phase 0 in progress.** This repository has a development environment and documented
architecture for the first execution milestone (see
[docs/phases/phase-0.md](docs/phases/phase-0.md)). There is no Rails application yet,
and product capabilities above are not implemented.

## Technology stack

| Area | Choice | State |
| --- | --- | --- |
| Language | Ruby 3.4 | In the dev container |
| Database | PostgreSQL 17 | Running through Compose |
| Coding agent CLI | OpenCode 2 | In the dev container |
| GitHub access | GitHub CLI | In the dev container |
| Framework | Rails 8 | Planned |
| Background jobs | Solid Queue | Planned |
| Front end | Hotwire, Stimulus, Tailwind CSS | Planned |
| Testing and linting | RSpec, RuboCop | Planned |

Planned items will be managed by the Gemfile once the application exists.

## Local setup

You need Docker Desktop, Git, and Cursor with its Dev Containers extension
(`anysphere.remote-containers`). Ruby, Rails, PostgreSQL and Node are not needed on
the Mac.

No `.env` file is required. To override the development defaults, copy `.env.example`
to `.env` before the first start.

### Open the dev container

1. Start Docker Desktop.
2. Open this folder in Cursor.
3. Open the Command Palette (`Cmd+Shift+P`) and run **Dev Containers: Reopen in
   Container**.
4. Open a terminal. The prompt should start with `dev@foundry:/workspaces/foundry`.

### Rebuild the dev container

Run **Dev Containers: Rebuild and Reopen in Container** after changing anything in
`.devcontainer/` or `compose.yaml`. From a Mac terminal, the equivalent is:

```bash
docker compose up -d --build
```

Project files, the database, installed gems, shell history and sign-ins survive a
rebuild.

## Run development commands

In a Cursor terminal inside the container, run commands directly. From a Mac terminal
in this directory:

```bash
docker compose up -d            # start
docker compose exec app bash    # open a shell in the container
docker compose exec app ruby --version
docker compose stop             # stop, keeping all data
```

Rails will use port 3000, which Cursor forwards to the Mac.

## Access PostgreSQL

Inside the container, `psql` is already configured:

```bash
psql
```

From a Mac terminal:

```bash
docker compose exec app psql
```

The server is `db:5432` on the Compose network and is not published to the Mac. The
default credentials are in `.env.example` and are for development only.

## Configure OpenCode

OpenCode in the container does not use any OpenCode sign-in on your Mac. Inside the
container:

```bash
opencode auth login    # connect a provider
opencode auth list     # check the result
opencode               # start
```

The sign-in is kept in a Docker volume, so it survives rebuilds and never enters the
repository or image. See [docs/development.md](docs/development.md#opencode).

## Troubleshooting

| Problem | What to do |
| --- | --- |
| `Cannot connect to the Docker daemon` | Start Docker Desktop. |
| The container will not start | Run `docker compose ps`, then `docker compose logs app db`. |
| `db` is unhealthy | Run `docker compose logs db`. |
| Password rejected after editing `.env` | PostgreSQL keeps its original password. See [Changing database credentials](docs/development.md#changing-database-credentials). |
| Build fails on a checksum | Do not bypass it. See [Upgrading versions](docs/development.md#upgrading-versions). |
| Cursor does not connect | Run **Dev Containers: Show Dev Containers Log**. |
| The image seems stale | Run `docker compose build --pull --no-cache`, then `docker compose up -d`. |

`docker compose down` is safe. `docker compose down --volumes` **permanently deletes**
this project's database, gems, shell history and sign-ins.

## Documentation

- [Development environment](docs/development.md)
- [Architecture](docs/architecture.md)
- [Phase 0](docs/phases/phase-0.md)
- [Roadmap](docs/roadmap.md)
- [Security](docs/security.md)
- [Testing](docs/testing.md)
- [Agent instructions](AGENTS.md)

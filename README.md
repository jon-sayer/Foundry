# Foundry

Foundry is an autonomous software engineering platform. It is intended to manage
multiple repositories, plan development tasks, run coding agents, review and test
their output, open pull requests, manage deployments and learn from past results.

The first application it will manage is Forge. Foundry should eventually be able to
contribute to its own development.

## Status

**Phase 0 in progress.** This repository has a development environment, documented
architecture for the first execution milestone (see
[docs/phases/phase-0.md](docs/phases/phase-0.md)) and a Rails application foundation
with tests, CI and background jobs. The application has no features yet: it serves the
Rails welcome page and a health check. The product capabilities above are not
implemented.

## Technology stack

| Area | Choice | State |
| --- | --- | --- |
| Language | Ruby 3.4 | In the dev container |
| Database | PostgreSQL 17 | Running through Compose |
| Coding agent CLI | OpenCode 2 | In the dev container |
| GitHub access | GitHub CLI | In the dev container |
| Framework | Rails 8.1 | Installed |
| Front end | Hotwire (Turbo, Stimulus), import maps, Tailwind CSS | Installed |
| Background jobs | Solid Queue | Installed; no application jobs yet |
| Testing and linting | RSpec, RuboCop | Installed |
| Security checks | Brakeman, Bundler Audit | Installed |
| CI | GitHub Actions | Runs on pull requests and `main` |
| Restricted worker | Docker Compose | Isolation only; demonstration tasks (FND-007) |

Gems are managed by the Gemfile.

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

## Start the application

Inside the container, from `/workspaces/foundry`:

```bash
bin/setup --skip-server    # install gems and prepare the databases
bin/dev                    # start Rails, the Tailwind watcher and Solid Queue
```

Open <http://localhost:3000> on the Mac. Cursor forwards the port while it is attached
to the container. The health check is at <http://localhost:3000/up>. Press `Ctrl+C` to
stop.

Without `--skip-server`, `bin/setup` also starts the application. See
[docs/development.md](docs/development.md#rails-application) for the console, database
and Tailwind commands.

## Run the checks

```bash
bin/ci                     # everything CI checks
bundle exec rspec          # tests only
```

See [docs/testing.md](docs/testing.md#running-the-checks) for the individual commands.

## Run development commands

In a Cursor terminal inside the container, run commands directly. From a Mac terminal
in this directory:

```bash
docker compose up -d            # start
docker compose exec app bash    # open a shell in the container
docker compose exec app bin/rails about
docker compose stop             # stop, keeping all data
```

Port 3000 is forwarded by Cursor, not published by Compose, so the application is not
reachable from the Mac when Cursor is not attached.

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
| Rails does not start, or a page has no styles | See [Application troubleshooting](docs/development.md#application-troubleshooting). |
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
- [Restricted worker](docs/worker.md)
- [Agent instructions](AGENTS.md)

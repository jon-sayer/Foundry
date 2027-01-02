# Development environment

Foundry is developed inside a Dev Container built with Docker Compose. The
configuration lives in `.devcontainer/devcontainer.json`, `.devcontainer/Dockerfile`
and `compose.yaml`.

## Services

| Service | Image | Purpose |
| --- | --- | --- |
| `app` | Built from `.devcontainer/Dockerfile` | Development shell and tools, as user `dev` (UID 1000) |
| `db` | `postgres:17.12-trixie` | PostgreSQL, reachable from `app` at `db:5432` |
| `worker` | Built from `worker/Dockerfile.worker` | Disposable worker, started by hand from the host. See [worker.md](worker.md) |
| `worker-stub` | Same as `worker` | Test endpoint for the worker, started by hand |

`app` runs `sleep infinity`, so it stays up whether or not Rails is running. The repository
is mounted at `/workspaces/foundry`. No ports are published to the Mac.

## Tool versions

Recorded from the built image on 31 December 2026.

| Tool | Version | How it is chosen |
| --- | --- | --- |
| Ruby | 3.4.13 | Pinned by the base image tag |
| RubyGems / Bundler | 3.6.9 / 2.6.9 | Bundled with Ruby |
| PostgreSQL server | 17.12 | Pinned by image tag |
| OpenCode | 2.7.0 | Pinned by version and SHA-256 |
| PostgreSQL client | 17.12 | Latest 17.x in Debian 13 at build time |
| GitHub CLI | 2.108.0 | Latest in GitHub's apt repository at build time |
| Git | 2.47.3 | Debian 13 at build time |

Node.js is not installed. Rails uses import maps and the standalone Tailwind CSS binary,
neither of which needs it.

Rails 8.1.4.1 and all other gems are locked in `Gemfile.lock` and installed in the
`bundle` volume, not in the image.

## Rails application

Run these inside the container, from `/workspaces/foundry`.

| Task | Command |
| --- | --- |
| Install gems and prepare databases | `bin/setup --skip-server` |
| Start Rails, the Tailwind watcher and Solid Queue | `bin/dev` |
| Start Rails only | `bin/rails server` |
| Start Solid Queue only | `bin/jobs` |
| Open a console | `bin/rails console` |
| Install gems | `bundle install` |
| Create or migrate the development, queue and test databases | `bin/rails db:prepare` |
| Build Tailwind CSS once | `bin/rails tailwindcss:build` |
| List routes | `bin/rails routes` |
| Check autoloading | `bin/rails zeitwerk:check` |
| Run every check | `bin/ci` |

`bin/setup` can be run again at any time. It also clears `log/` and `tmp/`, and starts
the application unless given `--skip-server`. `bin/setup --reset` **deletes and
recreates the development, queue and test databases**.

Tests, linting and security checks are described in [testing.md](testing.md#running-the-checks).

### Accessing the application

`bin/dev` listens on port 3000 inside the container, and Cursor forwards it to
<http://localhost:3000> on the Mac. `/` shows the Rails welcome page until a root route
exists. `/up` returns 200 when the application has booted. To check from inside the
container:

```bash
curl -i http://localhost:3000/up
```

To use another port, run `PORT=3001 bin/dev`.

### Tailwind CSS

The source file is `app/assets/tailwind/application.css`. The compiled file,
`app/assets/builds/tailwind.css`, is ignored by Git, so a fresh checkout has no styles
until `bin/dev` or `bin/rails tailwindcss:build` has run.

`bin/dev` runs the processes in `Procfile.dev` with Foreman. The watcher uses
`tailwindcss:watch[always]` because the plain watcher exits when there is no terminal,
which would stop the whole of `bin/dev`.

### Credentials

`config/credentials.yml.enc` is encrypted and committed. It contains only a generated
`secret_key_base`. Its key, `config/master.key`, is ignored by Git and exists only in the
checkout where the application was generated. Development and test run without it. Share
the key through a password manager, never through Git or chat.

### Application troubleshooting

| Problem | What to do |
| --- | --- |
| `Could not find … in locally installed gems` | Run `bundle install`. |
| `Address already in use` on port 3000 | Stop the other server, or run `PORT=3001 bin/dev`. |
| `A server is already running` | If no server is running, delete `tmp/pids/server.pid`. |
| A page has no styles, or a new class has no effect | Use `bin/dev`, or run `bin/rails tailwindcss:build`. |
| `database "foundry_…" does not exist` | Run `bin/rails db:prepare`. |
| `bin/dev` stops straight away | If `jobs` exited first, run `bin/rails db:prepare` to create the queue database. |
| Jobs are enqueued but never run | Start `bin/dev` or `bin/jobs`. |
| `cannot load such file -- …/rakefile` after switching branches | Docker's file sharing has a stale entry. See [Stale files](#stale-files-after-switching-branches). |
| Cannot connect to PostgreSQL | Run `psql`. If that fails too, run `docker compose ps` on the Mac. |
| `…DATABASE_URL is not supported` | Unset that variable. See [PostgreSQL](#postgresql). |
| `FOUNDRY_DATABASE_… must be set and not blank` | `RAILS_ENV` is `production`. See [Production settings](#production-settings). |
| Port 3000 does not open on the Mac | Check Cursor's **Ports** panel. |

### Stale files after switching branches

The Mac's filesystem ignores case, and Docker's file sharing can keep an entry for a file
that Git has replaced. Rake looks for `rakefile` first, so it can find the stale entry and
fail. Recreate the file:

```bash
git status --short Rakefile    # continue only if this prints nothing
rm Rakefile && sleep 1 && git checkout -- Rakefile
```

If that does not help, restart the container.

## Commands

Inside the container:

```bash
psql                             # development database
psql -l                          # list databases
opencode                         # coding agent
gh auth status                   # GitHub sign-in state
```

From a Mac terminal in the project directory:

```bash
docker compose ps                # status
docker compose up -d             # start
docker compose exec app bash     # shell
docker compose logs -f db        # follow logs
docker compose stop              # stop
docker compose up -d --build     # rebuild and restart
script/verify-worker             # verify worker isolation
```

Close the Cursor container window before running `docker compose up` from the Mac. It
can recreate a container that Cursor started, which disconnects Cursor. No data is
lost.

## Persistent data

Each checkout has its own named volumes, prefixed with the Compose project name.

| Volume | Path in `app` or `db` | Contents |
| --- | --- | --- |
| `bundle` | `/usr/local/bundle` | Installed gems |
| `cache` | `/home/dev/.cache` | Tool caches |
| `bash-history` | `/home/dev/.local/state/bash` | Shell history |
| `gh-config` | `/home/dev/.config/gh` | GitHub CLI sign-in |
| `opencode-config` | `/home/dev/.config/opencode` | OpenCode user settings |
| `opencode-data` | `/home/dev/.local/share/opencode` | OpenCode sign-ins and sessions |
| `postgres-data` | `/var/lib/postgresql/data` | Databases |

Anything else in the container's home directory is lost on rebuild.
`docker compose down` keeps the volumes. `docker compose down --volumes` permanently
deletes all of them.

## PostgreSQL

`PGHOST`, `PGPORT`, `PGUSER`, `PGPASSWORD` and `PGDATABASE` are set in `app`. Both
`psql` and the `pg` gem read them.

`config/database.yml` names each database explicitly. In every environment it refuses to
load if `DATABASE_URL`, or `PRIMARY_`, `CACHE_`, `QUEUE_` or `CABLE_DATABASE_URL`, is set,
even to an empty value. Rails would use the URL in place of these settings, so tests or
`bin/rails db:prepare` could change the wrong database.

| Environment | Database | Connection settings |
| --- | --- | --- |
| Development | `foundry_development` and `foundry_development_queue` | `PG*` variables from `compose.yaml` |
| Test | `foundry_test` | `PG*` variables from `compose.yaml` |
| Production | `foundry_production`, plus `_cache`, `_queue` and `_cable` | `FOUNDRY_DATABASE_*` variables |

Only `foundry_development` is created at first start. The `foundry` user is a superuser
in this development server, so `bin/rails db:prepare` can create the others.

### Production settings

There is no production deployment yet. When `RAILS_ENV` is `production`, Rails requires
`FOUNDRY_DATABASE_HOST`, `FOUNDRY_DATABASE_PORT`, `FOUNDRY_DATABASE_USER` and
`FOUNDRY_DATABASE_PASSWORD`. It stops while loading `config/database.yml` if:

- any of them is unset, empty or only whitespace, because the `pg` gem would otherwise
  fall back to the development `PG*` values;
- any of them contains a control character, such as a trailing newline;
- the port is not a whole number from 1 to 65535, without leading zeros.

Passwords need no quoting or escaping for YAML. Every production command that loads the
application needs these settings.

### Changing database credentials

PostgreSQL reads the `POSTGRES_*` values only when its volume is first created. To
change just the password later, change it in the database, put the same value in `.env`,
then recreate the containers:

```bash
docker compose exec app psql -c '\password'
docker compose up -d
```

To change the user or database name, either create them with SQL or start again with an
empty volume, which **deletes all local databases**:

```bash
docker compose down
docker volume rm foundry_postgres-data
docker compose up -d
```

## Background jobs

| Environment | Active Job adapter | Where jobs are stored |
| --- | --- | --- |
| Development | Solid Queue | `foundry_development_queue` |
| Test | Active Job test adapter | Memory; jobs run only when a spec asks |
| Production | Solid Queue | `foundry_production_queue` |

`bin/jobs` starts the Solid Queue supervisor, which runs the workers set in
`config/queue.yml`. `bin/dev` starts it for you. Do not also set `SOLID_QUEUE_IN_PUMA`, or
a second supervisor runs inside Puma. Development workers do not reload code, so restart
`bin/dev` after changing a job.

`bin/rails db:prepare` creates the queue database from `db/queue_schema.rb`. To check that
jobs really run, use `bin/rails queue:smoke_test`.

Solid Queue workers are **not** the autonomous coding workers in
[architecture.md](architecture.md). Solid Queue runs trusted Foundry code inside `app`,
with database access. Coding workers will run agent code in separate restricted containers
without it. That container exists (see [worker.md](worker.md)) but runs no agent yet.

Solid Cache and Solid Cable are used only in production. Development caches in memory.

## OpenCode

Sign in from inside the container:

```bash
opencode auth login     # choose a provider and follow the prompts
opencode auth list
opencode auth logout
```

You can also run `/connect` inside OpenCode. If a browser sign-in cannot return to the
container, choose an API key or device-code method where the provider offers one.

Credentials are saved in `~/.local/share/opencode/opencode.db`, in the `opencode-data`
volume. They survive rebuilds and are not in the image or repository. They are not
encrypted. Do not put provider keys in `.env`, `compose.yaml` or `.opencode/`.

Do not use `opencode upgrade`: the binary belongs to the image. Change the version in
the Dockerfile instead. Project agents belong in `.opencode/agents/`.

## Git and GitHub

When Cursor opens the container, it copies your Mac's `.gitconfig` and shares Git
credentials by default. See [security.md](security.md#what-cursor-shares-with-the-container).

Without Cursor, set an identity for this repository. It is stored in `.git/config`, so
it survives rebuilds:

```bash
git config user.name "Your Name"
git config user.email "you@example.com"
```

To use GitHub CLI in the container:

```bash
gh auth login
gh auth setup-git       # repeat after a rebuild
```

## Several checkouts

Compose names a project after its directory, so clones in differently named directories
get separate containers, networks and volumes. If two share a directory name, set
`COMPOSE_PROJECT_NAME` in one checkout's `.env`.

Linked checkouts made with `git worktree` start normally, but Git does not work inside
their containers: a worktree refers to the main repository by its path on the Mac, which
is not mounted. Use Git from the Mac for those, or use a separate clone.

## Upgrading versions

- **Ruby or PostgreSQL patch release:** change the tag in the Dockerfile or
  `compose.yaml`, then rebuild. For Ruby, change `.ruby-version` to match, and update
  the tag and digest in `worker/Dockerfile.worker`.
- **Ruby 3.5 or later:** also remove the `foundry_bundle` volume, because compiled gems
  are tied to the Ruby minor version.
- **PostgreSQL 18 or later:** export the data first. A new major version cannot read
  the old volume.
- **OpenCode:** change the version and both checksums in the Dockerfile. The digests
  are on the [releases page](https://github.com/anomalyco/opencode/releases).
- **Debian packages and GitHub CLI:** run `docker compose build --pull --no-cache`.

If the GitHub CLI keyring checksum fails, GitHub has probably rotated its key. Confirm
the new value in the
[official instructions](https://github.com/cli/cli/blob/trunk/docs/install_linux.md)
before changing it.

## Editor

Extensions are listed in `devcontainer.json`. Formatting on save is off for Ruby; run
`bin/rubocop -a` instead. `Shopify.ruby-lsp` may install its own gem into the `bundle`
volume the first time it starts.

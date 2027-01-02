# Disposable pricing fixture v1 (FND-006)

Only `template/README.md` (task and criteria), `template/pricing.rb` and
`template/test.rb` enter the new repository, at its root. `fixture.rb` builds
the repository; `acceptance.rb` checks behaviour separately. The reference
implementation lives only in `spec/fixtures/pricing_fixture_spec.rb`.

## Prepare a trusted baseline

From the Foundry root in the development container:

```ruby
require_relative "fixtures/pricing/fixture"

PricingFixture.prepare(Dir.tmpdir) do |repo|
  system("git", "-C", repo, "status", "--short", exception: true)
  system("ruby", "--disable-gems", "test.rb", chdir: repo, exception: true)
end
```

Pass an existing trusted temporary parent. Each call creates a private child,
yields its absolute path and removes it on block exit, including exceptions.
Keep the parent outside agent control. Preparation uses Ruby 3.4 and Git,
an empty Git template, synthetic local identity, fixed commit dates and an
isolated Git environment. No remote, gems, network or Foundry history needed.

## Pack and verify

The packer also needs GNU tar. It refuses existing output paths. Run in Bash
from the Foundry root with the **trusted baseline only**:

```bash
(
  set -eu
  work=$(mktemp -d)
  trap 'rm -rf -- "$work"' EXIT
  ruby fixtures/pricing/fixture.rb "$work/pricing.tar"
  echo "94f296890d23fece4e39de9a122989045df44bb3071b898a5bc3753926ae31bc  $work/pricing.tar" | sha256sum -c -
  mkdir "$work/repo"
  tar -xf "$work/pricing.tar" -C "$work/repo"
  git -C "$work/repo" fsck --strict
  test -z "$(git -C "$work/repo" status --porcelain)"
  ruby --disable-gems "$work/repo/test.rb"
  if message=$(ruby --disable-gems fixtures/pricing/acceptance.rb "$work/repo" 2>&1); then
    exit 1
  fi
  echo "$message"
  test "$message" = "Missing discounted_total"
)
```

Expect `Subtotal checks passed` then `Missing discounted_total`. With FND-003
installed, `bundle exec rspec spec/fixtures/pricing_fixture_spec.rb` also
exercises correct and incorrect temporary changes, test replacement/removal,
archive reproducibility, isolation and cleanup.

The SHA-256 above identifies the tar produced in the Linux development
container (Git 2.47.3). Git metadata and compression can vary across toolchains.
The portable baseline is the single `main` commit
`313bdfa03cee53c08073f55bbf3447f23bcb8f53`. Review and update fingerprints
when changing the template or packaging tools.

## FND-009 integration

Deliver the verified tar to fresh worker tmpfs and extract into an empty
directory before agent access. It includes `.git`; no clone, init, Foundry
mount or package installation is needed. Provide Ruby 3.4, Git, tar and
SHA-256 verification. Keep the expected digest and checker outside the
writable tree. Give the agent the README task. Retain the original commit ID
separately for FND-012 and discard the workspace after evidence collection.

After stopping the agent, run `ruby --disable-gems /readonly/acceptance.rb REPO`
only in restricted disposable execution with a clean environment, no credentials
and enforced resource limits. Require exit zero **and** `Pricing accepted`.
The checker exercises subtotal, discount boundaries, rounding, large integers
and invalid inputs without reading `test.rb`. Review test additions separately.
The checker loads candidate Ruby in its own process; malicious code could spoof
results. Treat them as evidence only. Never run agent output in Rails, `app`,
on the host or in Foundry CI.

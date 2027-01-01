# Run using bin/ci. Keep the checks in step with .github/workflows/ci.yml.

CI.run do
  step "Setup", "bin/setup --skip-server"

  step "Style: Ruby", "bin/rubocop"

  step "Security: Brakeman code analysis", "bin/brakeman --quiet --no-pager --exit-on-warn --exit-on-error"
  step "Security: Gem audit", "bin/bundler-audit check --update"

  step "Build: Autoloading", "bin/rails zeitwerk:check"
  step "Build: Tailwind CSS", "bin/rails tailwindcss:build"

  step "Tests: RSpec", "bundle exec rspec"
  step "Tests: Solid Queue", "bin/rails queue:smoke_test"
end

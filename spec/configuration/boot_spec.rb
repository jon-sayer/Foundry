require "rails_helper"
require "open3"

# Boots real processes, because environment-specific settings are only read at boot.
# None of them connects to a database.
RSpec.describe "Application boot", type: :configuration do
  let(:production_settings) do
    {
      "FOUNDRY_DATABASE_HOST" => "db.production.invalid",
      "FOUNDRY_DATABASE_PORT" => "5432",
      "FOUNDRY_DATABASE_USER" => "production-user",
      "FOUNDRY_DATABASE_PASSWORD" => "production-password"
    }
  end

  def run(*command, **variables)
    unset = ENV.keys.grep(/\AFOUNDRY_DATABASE_|DATABASE_URL\z/).to_h { |name| [ name, nil ] }
    Open3.capture2e(unset.merge(variables.transform_keys(&:to_s)), *command, chdir: Rails.root.to_s)
  end

  def boot(environment, **variables)
    code = "puts [ Rails.env, ActiveJob::Base.queue_adapter_name, SolidQueue::Record.connection_db_config.database ].join(' ')"
    run("bin/rails", "runner", code, RAILS_ENV: environment, SECRET_KEY_BASE_DUMMY: "1", **variables)
  end

  it "boots development without production settings, using Solid Queue in its own database" do
    output, status = boot("development")

    expect(status).to be_success, output
    expect(output).to include("development solid_queue foundry_development_queue")
  end

  it "boots production with valid settings" do
    output, status = boot("production", **production_settings)

    expect(status).to be_success, output
    expect(output).to include("production solid_queue foundry_production_queue")
  end

  it "does not boot production with a blank password" do
    output, status = boot("production", **production_settings, "FOUNDRY_DATABASE_PASSWORD" => "")

    expect(status).not_to be_success
    expect(output).to include("FOUNDRY_DATABASE_PASSWORD must be set and not blank")
  end

  # The server does not exist, so nothing could be changed if the command were to continue.
  %w[development test].each do |environment|
    it "does not prepare #{environment} databases chosen by DATABASE_URL" do
      output, status = run("bin/rails", "db:prepare",
        RAILS_ENV: environment, DATABASE_URL: "postgresql://db.invalid/foundry_#{environment}")

      expect(status).not_to be_success
      expect(output).to include("DATABASE_URL is not supported")
    end
  end

  it "does not run specs against foundry_test on a server chosen by DATABASE_URL" do
    output, status = run("bundle", "exec", "rspec", "--dry-run", "spec/requests",
      RAILS_ENV: "test", DATABASE_URL: "postgresql://db.invalid/foundry_test")

    expect(status).not_to be_success
    expect(output).to include("DATABASE_URL is not supported")
  end

  it "does not run specs in another environment" do
    output, status = run("bundle", "exec", "rspec", "--dry-run", "spec/requests", RAILS_ENV: "development")

    expect(status).not_to be_success
    expect(output).to include("Specs run only in the test environment, against foundry_test")
  end
end

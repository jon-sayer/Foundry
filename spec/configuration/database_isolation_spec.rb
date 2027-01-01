require "rails_helper"

RSpec.describe "Database isolation", type: :configuration do
  it "runs the specs against the test database" do
    database = ActiveRecord::Base.with_connection { |connection| connection.select_value("SELECT current_database()") }

    expect(database).to eq("foundry_test")
  end

  # Passing no variables also shows that neither environment needs production settings.
  it "gives development, its queue and test separate databases" do
    databases = %w[development test].to_h do |environment|
      [ environment, database_configurations(environment).to_h { |config| [ config.name, config.database ] } ]
    end

    expect(databases).to eq(
      "development" => { "primary" => "foundry_development", "queue" => "foundry_development_queue" },
      "test" => { "primary" => "foundry_test" }
    )
  end

  # Rails would otherwise use these in place of the databases above. The expected database
  # name on another server is refused too, so comparing names would not be enough.
  { "development" => "foundry_development", "test" => "foundry_test" }.each do |environment, database|
    %w[DATABASE_URL PRIMARY_DATABASE_URL CACHE_DATABASE_URL QUEUE_DATABASE_URL CABLE_DATABASE_URL].each do |name|
      it "refuses #{name} in #{environment}, without revealing it" do
        url = "postgresql://sensitive-user:sensitive-password@sensitive.invalid/#{database}"

        expect { database_configurations(environment, name => url) }.to raise_error(StandardError) { |error|
          expect(error.message).to include("#{name} is not supported")
          expect(error.full_message).not_to include("sensitive")
        }
      end
    end
  end
end

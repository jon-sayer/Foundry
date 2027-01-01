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
end

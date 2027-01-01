require "spec_helper"
ENV["RAILS_ENV"] ||= "test"
require_relative "../config/environment"

# Schema maintenance below can wipe a database. Stop first unless it is the test one, for
# example because RAILS_ENV is development. config/database.yml refuses DATABASE_URL.
databases = ActiveRecord::Base.configurations.configs_for(env_name: Rails.env).map(&:database)
unless Rails.env.test? && databases == [ "foundry_test" ]
  abort "Specs run only in the test environment, against foundry_test. Check RAILS_ENV."
end

require "rspec/rails"
require_relative "support/database_configuration"

begin
  ActiveRecord::Migration.maintain_test_schema!
rescue ActiveRecord::PendingMigrationError => e
  abort e.to_s.strip
end

RSpec.configure do |config|
  config.use_transactional_fixtures = true
  config.filter_rails_from_backtrace!

  config.include ActiveJob::TestHelper, type: :job
  config.include DatabaseConfiguration, type: :configuration
end

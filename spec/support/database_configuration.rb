# Loads config/database.yml through Rails' own parser as another environment. Nothing here
# opens a connection, and the process environment is restored before returning.
module DatabaseConfiguration
  VARIABLES = /\A(PG|FOUNDRY_DATABASE_)|DATABASE_URL\z/

  def database_configurations(environment, variables = {})
    original_env, original_rails_env = ENV.to_h, Rails.env

    ENV.delete_if { |name, _| name.match?(VARIABLES) }
    ENV.update(variables.compact)
    Rails.env = environment

    ActiveRecord::DatabaseConfigurations
      .new(Rails.application.config.database_configuration)
      .configs_for(env_name: environment)
  ensure
    ENV.replace(original_env)
    Rails.env = original_rails_env
  end
end

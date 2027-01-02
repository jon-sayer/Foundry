require "rails_helper"

# Regression coverage for REV-002-001: blank settings, and passwords that YAML read as
# something else, made production use the ambient PG* development settings.
# All values are synthetic, and nothing connects.
RSpec.describe "Production database configuration", type: :configuration do
  let(:settings) do
    {
      "FOUNDRY_DATABASE_HOST" => "db.production.invalid",
      "FOUNDRY_DATABASE_PORT" => "6543",
      "FOUNDRY_DATABASE_USER" => "production-user",
      "FOUNDRY_DATABASE_PASSWORD" => "production-password"
    }
  end

  # Present in every example, as they are in the dev container.
  let(:ambient) do
    {
      "PGHOST" => "ambient-host",
      "PGPORT" => "1111",
      "PGUSER" => "ambient-user",
      "PGPASSWORD" => "ambient-password",
      "PGDATABASE" => "ambient-database"
    }
  end

  def load_production(overrides = {})
    database_configurations("production", ambient.merge(settings, overrides))
  end

  def rejection(overrides)
    load_production(overrides)
    nil
  rescue => error
    error
  end

  it "uses exactly the given settings for every production database" do
    configurations = load_production.map { |config| config.configuration_hash.slice(:database, :host, :port, :username, :password) }

    expect(configurations).to eq(
      %w[foundry_production foundry_production_cache foundry_production_queue foundry_production_cable].map do |database|
        { database:, host: "db.production.invalid", port: "6543", username: "production-user", password: "production-password" }
      end
    )
  end

  %w[HOST PORT USER PASSWORD].each do |setting|
    { "missing" => nil, "empty" => "", "only whitespace" => " \t " }.each do |description, value|
      it "rejects a #{setting} that is #{description}, instead of using the PG* value" do
        expect(rejection("FOUNDRY_DATABASE_#{setting}" => value)&.message)
          .to include("FOUNDRY_DATABASE_#{setting} must be set and not blank")
      end
    end
  end

  [ "abc", "0", "-1", "65536", "100000", "5432x", "54.32", "0x10", "010", "5432,5433", " 5432" ].each do |port|
    it "rejects port #{port.inspect}" do
      expect(rejection("FOUNDRY_DATABASE_PORT" => port)&.message).to include("must be a whole number from 1 to 65535")
    end
  end

  %w[1 65535].each do |port|
    it "accepts port #{port}" do
      expect(load_production("FOUNDRY_DATABASE_PORT" => port).map { |config| config.configuration_hash[:port] }).to all(eq(port))
    end
  end

  {
    "hash characters" => [ "#leading", "middle #hash", "a#b" ],
    "YAML syntax" => [ "key: value", "&anchor", "*alias", "!tag", "%directive", "@at", "`tick", "{a: 1}", "[a]", "- item", "|", ">" ],
    "quotation marks" => [ %("double"), "'single'", "it's" ],
    "backslashes" => [ 'back\\slash', 'not\\na newline', '\\u0041' ],
    "YAML booleans" => %w[true false yes no on off],
    "YAML nulls" => %w[null ~ NULL],
    "numbers and dates" => %w[00123 1_000 0x1F 1e5 2027-01-01],
    "surrounding spaces" => [ " leading", "trailing ", " both " ],
    "ERB tags" => [ "<%= 1 + 1 %>" ],
    "non-ASCII characters" => [ "pässwörd", "\u{1F511}", "line\u2028separator" ]
  }.each do |description, passwords|
    it "keeps passwords with #{description} unchanged" do
      loaded = passwords.map { |password| load_production("FOUNDRY_DATABASE_PASSWORD" => password).map { |config| config.configuration_hash[:password] } }

      expect(loaded).to eq(passwords.map { |password| [ password ] * 4 })
    end
  end

  { "a trailing newline" => "secret\n", "a tab" => "sec\tret", "a delete character" => "sec\u007Fret", "a C1 control character" => "sec\u0085ret" }.each do |description, value|
    it "rejects a password with #{description}" do
      expect(rejection("FOUNDRY_DATABASE_PASSWORD" => value)&.message)
        .to include("FOUNDRY_DATABASE_PASSWORD must not contain control characters")
    end
  end

  %w[DATABASE_URL PRIMARY_DATABASE_URL CACHE_DATABASE_URL QUEUE_DATABASE_URL CABLE_DATABASE_URL].each do |name|
    it "rejects #{name}, which Rails would use in place of the settings" do
      expect(rejection(name => "postgresql://other.invalid/other")&.message).to include("#{name} is not supported")
    end
  end

  {
    "a blank setting" => { "FOUNDRY_DATABASE_HOST" => "" },
    "an invalid port" => { "FOUNDRY_DATABASE_PORT" => "sensitive-port" },
    "a control character" => { "FOUNDRY_DATABASE_PASSWORD" => "sensitive-password\n" },
    "invalid UTF-8" => { "FOUNDRY_DATABASE_PASSWORD" => "sensitive-password\xFF" },
    "a database URL" => { "DATABASE_URL" => "postgresql://sensitive-user:sensitive-password@sensitive.invalid/sensitive" }
  }.each do |description, overrides|
    it "does not reveal any value when rejecting #{description}" do
      error = rejection(overrides)

      expect(error).to be_present
      expect(error.full_message).not_to match(/sensitive|db\.production\.invalid|production-user|production-password|ambient-/)
    end
  end
end

# Loaded by .rspec for every run. Keep it light: Rails belongs in rails_helper.
RSpec.configure do |config|
  config.disable_monkey_patching!

  config.mock_with :rspec do |mocks|
    mocks.verify_partial_doubles = true
  end

  # Repeat a run with the seed it prints: bundle exec rspec --seed 1234
  config.order = :random
  Kernel.srand config.seed
end

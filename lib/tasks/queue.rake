namespace :queue do
  desc "Check that a separate Solid Queue process runs a real job (development only)"
  task smoke_test: :environment do
    QueueSmokeTest.run
  end
end

require "rails_helper"

# Uses the Active Job test adapter. bin/rails queue:smoke_test exercises the real queue.
RSpec.describe QueueSmokeTest, type: :job do
  it "records the process that ran its job" do
    marker = described_class.marker("spec")

    perform_enqueued_jobs { described_class::Job.perform_later("spec") }

    expect(marker.read).to eq(Process.pid.to_s)
  ensure
    marker.delete if marker.exist?
  end

  %w[test production].each do |environment|
    it "refuses to run in #{environment}" do
      allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new(environment))

      expect { described_class.run }.to raise_error(described_class::Error, /only in development/)
      expect(enqueued_jobs).to be_empty
    end
  end

  it "refuses to run in development against another queue database" do
    allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new("development"))

    expect { described_class.run }.to raise_error(described_class::Error, /foundry_development_queue/)
    expect(enqueued_jobs).to be_empty
  end
end

require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../../worker/entrypoint"
require_relative "../../worker/stub"

RSpec.describe WorkerEntrypoint do
  around do |example|
    Dir.mktmpdir do |dir|
      @workspace = dir
      example.run
    end
  end

  # Runs the supervisor in its own process, as the container does.
  def run_worker(*args, env: {})
    code = 'require "./entrypoint"; exit WorkerEntrypoint.main(ARGV[1..], ENV, ARGV[0])'
    out, status = Open3.capture2(env, RbConfig.ruby, "-e", code, "--", @workspace, *args,
                                 chdir: File.expand_path("../../worker", __dir__))
    [ status.exitstatus, out.lines.map { |line| JSON.parse(line)["event"] } ]
  end

  it "defaults to a 60 second self-check" do
    expect(described_class.parse([])).to include(task: "self-check", deadline: 60)
    expect(described_class.parse(%w[--deadline 300 hold 5])).to eq(task: "hold", deadline: 300, duration: 5)
  end

  [ %w[sh -c id], %w[--deadline 301 hold], %w[--deadline 0 hold], %w[--deadline], %w[fail now], %w[hold 1.5] ].each do |args|
    it "rejects #{args.join(' ')}" do
      expect { described_class.parse(args) }.to raise_error(described_class::UsageError)
    end
  end

  it "fails deterministically" do
    expect(run_worker("fail")).to eq([ 3, %w[started failed finished] ])
  end

  it "requires an empty workspace" do
    expect(run_worker("workspace").first).to eq(0)
    expect(run_worker("workspace").first).to eq(1)
  end

  it "stops a task at its deadline" do
    expect(run_worker("--deadline", "1", "hold")).to eq([ 124, %w[started timed_out] ])
  end

  it "checks the endpoint identity and nonce" do
    server = TCPServer.new("127.0.0.1", 0)
    thread = Thread.new { WorkerStub.serve(server, "n1") }
    url = "http://127.0.0.1:#{server.addr[1]}"
    expect(run_worker("endpoint", env: { "WORKER_ENDPOINT" => url, "WORKER_EXPECT_NONCE" => "n1" }).first).to eq(0)
    expect(run_worker("endpoint", env: { "WORKER_ENDPOINT" => url, "WORKER_EXPECT_NONCE" => "n2" }).first).to eq(1)
    expect(run_worker("endpoint", env: { "WORKER_ENDPOINT" => "file:///etc/passwd" }).first).to eq(1)
  ensure
    thread&.kill
    server&.close
  end
end

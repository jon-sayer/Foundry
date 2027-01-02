require "json"
require "yaml"
require_relative "../../script/worker_verification/runner"

# Exercises the host verifier's rules with synthetic evidence. No Docker is needed.
RSpec.describe WorkerVerification::Evaluator do
  let(:nonce) { "abc123" }
  let(:network) { "foundry-verify-x_execution" }

  def blocked(target = "tcp,10.0.0.2,80")
    [ { "control" => { "target" => target, "result" => "connected" },
        "worker" => { "target" => target, "result" => "unreachable" } } ]
  end

  def process_facts(pid)
    { "pid" => pid, "name" => "ruby", "uid" => [ 10_001 ] * 4, "gid" => [ 10_001 ] * 4, "groups" => [ 10_001 ],
      "caps" => WorkerVerification::CAPS.to_h { |c| [ c, "0000000000000000" ] },
      "no_new_privs" => "1", "seccomp" => "2", "env" => %w[PATH HOME], "canary" => false }
  end

  def run_facts(code, *events)
    { "exit_code" => code, "events" => events, "removed" => true, "timed_out" => false, "seconds" => 0.5 }
  end

  let(:evidence) do
    storage = WorkerVerification::STORAGE
    runs = WorkerVerification::LIFECYCLE.transform_values { |code, event| run_facts(code, *[ event ].compact) }
    runs["timeout-kill"]["events"].unshift("killed")
    runs["endpoint"] = run_facts(0, "finished")
    runs["endpoint-wrong-nonce"] = run_facts(1, "finished")
    runs["workspace-1"] = run_facts(0, "finished")
    runs["workspace-2"] = run_facts(0, "finished")
    empty = storage.transform_values { nil }
    {
      "nonce" => nonce,
      "compose_problems" => [],
      "default_services" => %w[db app],
      "default_started" => %w[app db],
      "image_volumes" => [],
      "canary_leaked" => false,
      "swap_supported" => true,
      "versions" => { "engine" => "29.10.2", "runc" => "1.5.3", "desktop" => "4.103.0" },
      "container" => {
        "Config" => { "User" => "10001:10001", "Env" => [ "PATH=/usr/bin" ] },
        "Mounts" => [],
        "NetworkSettings" => { "Networks" => { network => { "Gateway" => "" } } },
        "HostConfig" => {
          "Privileged" => false, "IpcMode" => "private", "CgroupnsMode" => "private", "PidMode" => "",
          "SecurityOpt" => [ "no-new-privileges:true" ], "MaskedPaths" => [ "/proc/kcore" ],
          "ReadonlyPaths" => [ "/proc/sys" ], "CapDrop" => [ "ALL" ], "CapAdd" => nil, "ReadonlyRootfs" => true,
          "Tmpfs" => WorkerVerification::TMPFS.transform_values { "rw" }, "ShmSize" => 64 * 1024 * 1024,
          "NanoCpus" => 2_000_000_000, "Memory" => 2**31, "MemorySwap" => 2**31, "PidsLimit" => 256,
          "NetworkMode" => network, "PortBindings" => {}, "RestartPolicy" => { "Name" => "no" }
        }
      },
      "facts" => {
        "processes" => [ process_facts(1), process_facts(7) ],
        "mounts" => [ { "path" => "/", "options" => [ "ro" ], "type" => "overlay" },
                      { "path" => "/proc/kcore", "options" => [ "rw" ], "type" => "tmpfs" } ] +
                    storage.keys.map { |p| { "path" => p, "options" => WorkerVerification::FLAGS, "type" => "tmpfs" } },
        "storage" => storage.transform_values do |bytes|
          { "write" => "writable", "bytes" => bytes, "inodes" => 65_536, "uid" => 10_001, "gid" => 10_001, "mode" => "700" }
        end,
        "read_only" => { "/var/tmp" => "Errno::EROFS", "/etc" => "Errno::EROFS", "/opt/foundry" => "Errno::EROFS" },
        "cgroup" => { "cpu.max" => "200000 100000", "memory.max" => (2**31).to_s, "memory.swap.max" => "0", "pids.max" => "256" },
        "docker_sockets" => [], "ssh_sockets" => [], "sockets" => [], "host_paths" => [], "credentials" => [],
        "setuid" => [], "routes" => [ { "dest" => "172.20.0.0", "gateway" => "0.0.0.0", "mask" => "255.255.0.0" } ],
        "interfaces" => %w[eth0 lo], "ipv6" => []
      },
      "network" => { "Name" => network, "Driver" => "bridge", "Internal" => true, "EnableIPv6" => false,
                     "Options" => { WorkerVerification::GATEWAY_MODE => "isolated" },
                     "IPAM" => { "Config" => [ { "Subnet" => "172.20.0.0/16" } ] } },
      "network_members" => %w[worker worker-stub],
      "probes" => {
        "endpoint" => %w[worker-stub 172.20.0.2].map { |t| { "target" => t, "result" => "connected", "status" => 200, "nonce" => nonce } },
        "db" => blocked, "app" => blocked, "service" => blocked, "host" => blocked, "outside" => blocked
      },
      "runs" => runs,
      "disposal" => { "written" => storage.transform_values { nonce }, "after_restart" => empty.dup,
                      "next_container" => empty.dup, "diff" => [], "volumes" => [] },
      "leftovers" => []
    }
  end

  def host = evidence["container"]["HostConfig"]
  def facts = evidence["facts"]
  def status_of(id, required: []) = described_class.new(evidence, required: required).evaluate(id)["status"]

  it "passes complete, valid evidence" do
    results = described_class.new(evidence).results
    expect(results.select { |r| r["mandatory"] && r["status"] != "PASS" }).to eq([])
    expect(described_class.verdict(results)).to eq("PASS")
  end

  it "marks every mandatory check unverified without evidence" do
    results = described_class.new({}).results
    expect(results.map { |r| r["status"] }.uniq).to eq([ "UNVERIFIED" ])
    expect(described_class.verdict(results)).to eq("UNVERIFIED")
    expect(described_class.verdict([])).to eq("UNVERIFIED")
  end

  it "has a rule for every check" do
    (WorkerVerification::MANDATORY.keys + WorkerVerification::OPTIONAL.keys).each do |id|
      expect(described_class.private_method_defined?("check_#{id}")).to be(true), id
    end
  end

  mutations = {
    "compose_config" => ->(e) { e["compose_problems"] << "bad" },
    "dev_startup" => ->(e) { e["default_started"] << "worker" },
    "user" => ->(e) { e["facts"]["processes"][1]["uid"] = [ 0 ] * 4 },
    "privileges" => ->(e) { e["container"]["HostConfig"]["Privileged"] = true },
    "capabilities" => ->(e) { e["facts"]["processes"][0]["caps"]["CapBnd"] = "00000000a80425fb" },
    "read_only_root" => ->(e) { e["facts"]["read_only"]["/var/tmp"] = "Errno::EACCES" },
    "mounts" => ->(e) { e["container"]["Mounts"] << { "Type" => "bind", "Destination" => "/src" } },
    "docker_socket" => ->(e) { e["facts"]["docker_sockets"] << "/var/run/docker.sock" },
    "ssh_agent" => ->(e) { e["facts"]["processes"][0]["env"] << "SSH_AUTH_SOCK" },
    "credentials" => ->(e) { e["container"]["Config"]["Env"] << "PGPASSWORD=hunter2" },
    "storage" => ->(e) { e["facts"]["mounts"].last["options"] = %w[rw] },
    "storage_limits" => ->(e) { e["facts"]["storage"]["/workspace"]["bytes"] = 2**33 },
    "cpu_limit" => ->(e) { e["facts"]["cgroup"]["cpu.max"] = "max 100000" },
    "memory_limit" => ->(e) { e["facts"]["cgroup"]["memory.max"] = "max" },
    "swap_limit" => ->(e) { e["facts"]["cgroup"]["memory.swap.max"] = "max" },
    "pids_limit" => ->(e) { e["facts"]["cgroup"]["pids.max"] = "max" },
    "network_config" => ->(e) { e["network_members"] << "app" },
    "endpoint" => ->(e) { e["probes"]["endpoint"][0]["nonce"] = "other" },
    "db_isolation" => ->(e) { e["probes"]["db"][0]["worker"]["result"] = "connected" },
    "app_isolation" => ->(e) { e["probes"]["app"][0]["worker"]["result"] = "refused" },
    "service_isolation" => ->(e) { e["probes"]["service"][0]["worker"]["result"] = "connected" },
    "host_isolation" => ->(e) { e["probes"]["host"][0]["worker"]["result"] = "connected" },
    "egress" => ->(e) { e["facts"]["routes"] << { "dest" => "0.0.0.0", "gateway" => "172.20.0.1", "mask" => "0.0.0.0" } },
    "exit_codes" => ->(e) { e["runs"]["fail"]["exit_code"] = 0 },
    "timeout" => ->(e) { e["runs"]["timeout"]["timed_out"] = true },
    "termination" => ->(e) { e["runs"]["terminate"]["exit_code"] = 137 },
    "removal" => ->(e) { e["runs"]["kill"]["removed"] = false },
    "disposal" => ->(e) { e["disposal"]["after_restart"]["/workspace"] = "abc123" },
    "cleanup" => ->(e) { e["leftovers"] << "leftover" },
    "runtime_support" => ->(e) { e["versions"]["engine"] = "28.4.0" }
  }.tap do |cases|
    it("covers every mandatory check") { expect(cases.keys).to match_array(WorkerVerification::MANDATORY.keys) }
  end.each do |id, mutate|
    it "fails #{id} on invalid evidence and blocks acceptance" do
      mutate.call(evidence)
      expect(status_of(id)).to eq("FAIL")
      expect(described_class.verdict(described_class.new(evidence).results)).to eq("FAIL")
    end
  end

  it "never reports environment values" do
    evidence["container"]["Config"]["Env"] << "PGPASSWORD=hunter2"
    detail = described_class.new(evidence).evaluate("credentials")["detail"]
    expect(detail).to include("PGPASSWORD")
    expect(detail).not_to include("hunter2")
  end

  it "does not accept a DNS failure or a failed control as isolation" do
    evidence["probes"]["db"][0]["worker"]["result"] = "unresolved"
    expect(status_of("db_isolation")).to eq("UNVERIFIED")
    evidence["probes"]["host"][0]["control"]["result"] = "timeout"
    expect(status_of("host_isolation")).to eq("UNVERIFIED")
    expect(described_class.verdict(described_class.new(evidence).results)).to eq("UNVERIFIED")
  end

  it "prefers a failure over an unverified probe" do
    evidence["probes"]["host"] = blocked + blocked("tcp,10.0.0.3,80")
    evidence["probes"]["host"][0]["control"]["result"] = "timeout"
    evidence["probes"]["host"][1]["worker"]["result"] = "connected"
    expect(status_of("host_isolation")).to eq("FAIL")
  end

  it "treats unsupported or missing kernel limits as unverified" do
    evidence["swap_supported"] = false
    facts["cgroup"]["pids.max"] = nil
    expect(status_of("swap_limit")).to eq("UNVERIFIED")
    expect(status_of("pids_limit")).to eq("UNVERIFIED")
  end

  it "rejects a bridge gateway and extra mounts seen only inside the container" do
    evidence["network"]["IPAM"]["Config"][0]["Gateway"] = "172.20.0.1"
    facts["mounts"] << { "path" => "/data", "options" => [ "rw" ], "type" => "ext4" }
    host["CapAdd"] = [ "NET_ADMIN" ]
    expect(%w[network_config mounts capabilities].map { |id| status_of(id) }).to all(eq("FAIL"))
  end

  it "judges runtime versions against the reviewed baseline" do
    { "1.2.5" => "FAIL", "1.3.6" => "FAIL", "1.4.3" => "FAIL", "1.4.4" => "PASS", "1.5.3" => "PASS",
      "1.6.0-rc.1" => "FAIL", "1.7.0" => "UNVERIFIED", "" => "UNVERIFIED" }.each do |runc, expected|
      evidence["versions"]["runc"] = runc
      expect(status_of("runtime_support")).to eq(expected), runc
    end
  end

  it "requires optional checks only when requested" do
    expect(described_class.new(evidence).results.map { |r| r["id"] }).not_to include("stress_cpu")
    results = described_class.new(evidence, required: [ "stress_cpu" ]).results
    expect(described_class.verdict(results)).to eq("UNVERIFIED")

    evidence["probes"]["external"] = blocked
    evidence["probes"]["external_dns"] = [ { "target" => "x", "control" => "answered", "worker" => "answered" } ]
    expect(status_of("external_live")).to eq("FAIL")
  end
end

RSpec.describe WorkerVerification::ComposeReview do
  let(:project) { "foundry-verify-x" }
  let(:config) do
    hardened = { "build" => { "context" => "/repo/worker", "dockerfile" => "Dockerfile.worker" },
                 "user" => "10001:10001", "read_only" => true, "cap_drop" => [ "ALL" ],
                 "security_opt" => [ "no-new-privileges:true" ], "networks" => { "execution" => nil } }
    {
      "services" => {
        "app" => { "networks" => { "default" => nil }, "volumes" => [ { "type" => "bind", "source" => "/repo" } ],
                   "environment" => { "PGPASSWORD" => "dev" } },
        "db" => { "image" => "postgres:17", "networks" => { "default" => nil },
                  "volumes" => [ { "type" => "volume", "source" => "postgres-data" } ] },
        "worker" => hardened.merge("profiles" => [ "worker" ], "environment" => { "WORKER_ENDPOINT" => "http://worker-stub:8080" }),
        "worker-stub" => hardened.merge("profiles" => [ "worker-test" ], "environment" => { "STUB_NONCE" => "" })
      },
      "networks" => {
        "default" => { "name" => "#{project}_default", "ipam" => {} },
        "execution" => { "name" => "#{project}_execution", "driver" => "bridge", "internal" => true, "ipam" => {},
                         "driver_opts" => { WorkerVerification::GATEWAY_MODE => "isolated" } }
      },
      "volumes" => { "postgres-data" => { "name" => "#{project}_postgres-data" } }
    }
  end

  def review = described_class.review(config, "/repo", project)

  it "accepts the expected configuration" do
    expect(review).to eq([])
  end

  {
    "a bind mount" => ->(c) { c["services"]["worker"]["volumes"] = [ { "type" => "bind", "source" => "/repo" } ] },
    "the API socket" => ->(c) { c["services"]["worker"]["use_api_socket"] = true },
    "an inherited secret" => ->(c) { c["services"]["worker"]["environment"]["GH_TOKEN"] = "x" },
    "a wider build context" => ->(c) { c["services"]["worker"]["build"] = { "context" => "/repo", "dockerfile" => "Dockerfile.worker" } },
    "an external volume" => ->(c) { c["volumes"]["postgres-data"] = { "name" => "foundry_postgres-data", "external" => true } },
    "app on execution" => ->(c) { c["services"]["app"]["networks"]["execution"] = nil },
    "a non-internal network" => ->(c) { c["networks"]["execution"]["internal"] = false },
    "a missing profile" => ->(c) { c["services"]["worker"].delete("profiles") }
  }.each do |name, mutate|
    it "rejects #{name}" do
      mutate.call(config)
      expect(review).not_to be_empty
    end
  end

  it "builds a test project without host mounts, volumes or developer settings" do
    test = WorkerVerification::Runner.test_config(config, "image:test", "n")
    expect(described_class.review_test(test)).to eq([])
    expect(JSON.generate(test)).not_to include("/repo", "PGPASSWORD", "postgres-data")
    expect(test["services"]["worker"]["networks"].keys).to eq([ "execution" ])
    test["services"]["app"]["volumes"] = []
    expect(described_class.review_test(test)).not_to be_empty
  end
end

RSpec.describe WorkerVerification::Runner do
  it "accepts only local Docker sockets" do
    expect(described_class.local_endpoint?("unix:///var/run/docker.sock")).to be(true)
    [ "tcp://10.0.0.1:2375", "ssh://host", "" ].each do |endpoint|
      expect(described_class.local_endpoint?(endpoint)).to be(false)
    end
  end

  it "enforces command timeouts" do
    result = WorkerVerification::Shell.new("PATH" => ENV["PATH"]).run("sleep", "30", timeout: 0.2)
    expect(result.timed_out).to be(true)
    expect(result.ok?).to be(false)
  end
end

RSpec.describe "compose.yaml worker services" do
  let(:compose) { YAML.safe_load(File.read(File.expand_path("../../compose.yaml", __dir__)), aliases: true) }

  it "keeps the worker behind a profile and alone with the stub on execution" do
    services = compose["services"]
    expect(services["worker"]["profiles"]).to eq([ "worker" ])
    expect(services.select { |_, s| Array(s["networks"]).include?("execution") }.keys).to contain_exactly("worker", "worker-stub")
    expect(services["worker"].keys & %w[volumes ports env_file depends_on privileged cap_add]).to be_empty
    expect(compose["networks"]["execution"]).to include("internal" => true)
  end
end

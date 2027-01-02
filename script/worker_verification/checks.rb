require "ipaddr"

# Pure evaluation of collected evidence. Nothing here runs Docker, so every rule can be
# tested with synthetic evidence. This file and runner.rb must stay compatible with the
# Ruby 2.6 that ships with macOS.
module WorkerVerification
  PASS = "PASS".freeze
  FAIL = "FAIL".freeze
  UNVERIFIED = "UNVERIFIED".freeze

  class Failure < StandardError; end
  class Missing < StandardError; end

  ID = 10_001
  MIB = 1024 * 1024
  MEMORY = 2048 * MIB
  PIDS = 256
  CPUS = 2
  TMPFS = { "/workspace" => 256 * MIB, "/home/worker" => 256 * MIB, "/tmp" => 256 * MIB }.freeze
  STORAGE = TMPFS.merge("/dev/shm" => 64 * MIB).freeze
  INODES = 65_536
  FLAGS = %w[rw nosuid nodev noexec].freeze
  GATEWAY_MODE = "com.docker.network.bridge.gateway_mode_ipv4".freeze
  CAPS = %w[CapInh CapPrm CapEff CapBnd CapAmb].freeze

  ALLOWED_ENV = %w[PATH HOSTNAME HOME LANG RUBY_VERSION RUBY_DOWNLOAD_URL RUBY_DOWNLOAD_SHA256
                   GEM_HOME BUNDLE_SILENCE_ROOT_WARNING BUNDLE_APP_CONFIG BUNDLE_USER_HOME
                   WORKER_ENDPOINT WORKER_EXPECT_NONCE].freeze
  SSH_ENV = %w[SSH_AUTH_SOCK SSH_AGENT_PID SSH_CONNECTION SSH_CLIENT].freeze
  DOCKER_ENV = %w[DOCKER_HOST DOCKER_CONFIG DOCKER_CERT_PATH DOCKER_CONTEXT].freeze

  STANDARD_MOUNTS = %w[/ /proc /dev /dev/pts /dev/mqueue /sys /sys/fs/cgroup /etc/hosts
                       /etc/hostname /etc/resolv.conf /usr/sbin/docker-init /sbin/docker-init].freeze

  # Exit code and final event expected from each lifecycle run.
  LIFECYCLE = {
    "self-check" => [ 0, "finished" ],
    "fail" => [ 3, "finished" ],
    "unknown-task" => [ 64, "usage_error" ],
    "deadline-too-long" => [ 64, "usage_error" ],
    "hold" => [ 0, "finished" ],
    "timeout" => [ 124, "timed_out" ],
    "timeout-kill" => [ 124, "timed_out" ],
    "terminate" => [ 143, "terminated" ],
    "kill" => [ 137, nil ]
  }.freeze

  # Only these outcomes show that no connection was possible. "refused" means a host answered.
  BLOCKED = %w[unreachable timeout].freeze

  # Runtime baseline reviewed on 2027-01-02. See docs/worker.md.
  ENGINE_MAJOR = 29
  RUNC_MINIMUM = { [ 1, 4 ] => [ 1, 4, 4 ], [ 1, 5 ] => [ 1, 5, 3 ], [ 1, 6 ] => [ 1, 6, 0 ] }.freeze
  DESKTOP_MINIMUM = [ 4, 78, 0 ].freeze

  MANDATORY = {
    "compose_config" => "Reviewed Compose configuration",
    "dev_startup" => "Default startup excludes the worker",
    "user" => "Non-root user and group",
    "privileges" => "No privileged mode or privilege escalation",
    "capabilities" => "No Linux capabilities",
    "read_only_root" => "Read-only root filesystem",
    "mounts" => "No unintended mounts",
    "docker_socket" => "No Docker socket",
    "ssh_agent" => "No SSH agent",
    "credentials" => "No credentials",
    "storage" => "Temporary writable storage",
    "storage_limits" => "Temporary storage limits",
    "cpu_limit" => "CPU limit",
    "memory_limit" => "Memory limit",
    "swap_limit" => "Swap disabled",
    "pids_limit" => "Process limit",
    "network_config" => "Isolated execution network",
    "endpoint" => "Controlled endpoint connectivity",
    "db_isolation" => "PostgreSQL isolation",
    "app_isolation" => "Rails isolation",
    "service_isolation" => "Isolation from other Compose services",
    "host_isolation" => "Host service isolation",
    "egress" => "External egress restriction",
    "exit_codes" => "Deterministic exit codes",
    "timeout" => "Deadline enforcement",
    "termination" => "Termination handling",
    "removal" => "Container removal",
    "disposal" => "Workspace destruction",
    "cleanup" => "Cleanup of test resources",
    "runtime_support" => "Supported, patched container runtime"
  }.freeze

  OPTIONAL = {
    "external_live" => "Live external egress probe",
    "stress_cpu" => "CPU saturation",
    "stress_memory" => "Memory exhaustion",
    "stress_pids" => "Process exhaustion",
    "stress_storage" => "Storage exhaustion"
  }.freeze

  # Judges one evidence hash. Missing evidence is UNVERIFIED, never PASS.
  class Evaluator
    # `required` promotes optional checks that the operator asked for.
    def initialize(evidence, required: [])
      @e = evidence
      @required = required
    end

    def results
      checks = MANDATORY.map { |id, title| [ id, title, true ] }
      OPTIONAL.each do |id, title|
        mandatory = @required.include?(id)
        checks << [ id, title, mandatory ] if mandatory || id == "external_live"
      end
      checks.map { |id, title, mandatory| evaluate(id, title, mandatory) }
    end

    def evaluate(id, title = id, mandatory = true)
      status, detail =
        begin
          [ PASS, send("check_#{id}") ]
        rescue Failure => e
          [ FAIL, e.message ]
        rescue Missing => e
          [ UNVERIFIED, e.message ]
        rescue StandardError => e
          [ UNVERIFIED, "evidence could not be evaluated (#{e.class})" ]
        end
      { "id" => id, "control" => title, "mandatory" => mandatory, "status" => status, "detail" => detail.to_s }
    end

    def self.verdict(results)
      mandatory = results.select { |r| r["mandatory"] }
      return UNVERIFIED if mandatory.empty?
      return FAIL if mandatory.any? { |r| r["status"] == FAIL }
      return UNVERIFIED unless mandatory.all? { |r| r["status"] == PASS }

      PASS
    end

    private

    def need(*path)
      value = path.reduce(@e) { |node, key| node.is_a?(Hash) ? node[key] : nil }
      raise Missing, "no evidence for #{path.join('.')}" if value.nil?

      value
    end

    def expect(condition, message)
      raise Failure, message unless condition
    end

    def host
      need("container", "HostConfig")
    end

    def facts(key)
      need("facts", key)
    end

    def processes
      list = facts("processes")
      raise Missing, "too few processes observed" if list.size < 2

      list
    end

    def blank?(value)
      value.nil? || (value.respond_to?(:empty?) && value.empty?)
    end

    def env_names
      configured = need("container", "Config", "Env").map { |pair| pair.split("=", 2).first }
      observed = processes.flat_map do |process|
        raise Missing, "environment of process #{process['pid']} unreadable" if process["env"].nil?

        process["env"]
      end
      (configured + observed).uniq
    end

    def mount(path)
      facts("mounts").reverse.find { |m| m["path"] == path }
    end

    def check_compose_config
      problems = need("compose_problems")
      expect(problems.empty?, problems.join("; "))
      "worker and stub match the allowlist; test project has no host mounts or volumes"
    end

    def check_dev_startup
      configured = need("default_services").sort
      started = need("default_started").sort
      expect(configured == %w[app db], "default services are #{configured.join(', ')}")
      expect(started == %w[app db], "default startup ran #{started.join(', ')}")
      "only app and db start by default"
    end

    def check_user
      expect(need("container", "Config", "User") == "#{ID}:#{ID}", "configured user is not #{ID}:#{ID}")
      expect(blank?(host["GroupAdd"]), "supplementary groups configured")
      processes.each do |p|
        expect(p["uid"] == [ ID ] * 4 && p["gid"] == [ ID ] * 4, "process #{p['name']} runs as #{p['uid'].inspect}")
        expect((p["groups"] - [ ID ]).empty?, "process #{p['name']} has extra groups")
      end
      "all #{processes.size} processes run as #{ID}:#{ID}"
    end

    def check_privileges
      expect(need("container", "HostConfig", "Privileged") == false, "container is privileged")
      %w[Devices DeviceRequests DeviceCgroupRules VolumesFrom Sysctls].each do |key|
        expect(blank?(host[key]), "#{key} is set")
      end
      %w[PidMode UTSMode UsernsMode].each { |key| expect(blank?(host[key]), "#{key} is #{host[key]}") }
      expect(host["IpcMode"] == "private", "IPC namespace is not private")
      expect(host["CgroupnsMode"] == "private", "cgroup namespace is not private")
      expect(host["SecurityOpt"] == [ "no-new-privileges:true" ], "unexpected security options")
      expect(!blank?(host["MaskedPaths"]) && !blank?(host["ReadonlyPaths"]), "masked or read-only paths disabled")
      expect(host["OomKillDisable"] != true, "OOM killer disabled")
      processes.each do |p|
        expect(p["no_new_privs"] == "1", "NoNewPrivs is off for #{p['name']}")
        expect(p["seccomp"] == "2", "seccomp is off for #{p['name']}")
      end
      expect(facts("setuid").empty?, "setuid files present: #{facts('setuid').first(3).join(', ')}")
      "unprivileged, NoNewPrivs=1, seccomp filtering, private namespaces"
    end

    def check_capabilities
      expect(Array(host["CapDrop"]).map(&:upcase).include?("ALL"), "CapDrop does not include ALL")
      expect(blank?(host["CapAdd"]), "capabilities added")
      processes.each do |p|
        CAPS.each do |set|
          value = p["caps"] && p["caps"][set]
          raise Missing, "#{set} not reported" if value.nil?

          expect(value =~ /\A0+\z/, "#{set}=#{value} for #{p['name']}")
        end
      end
      "all capability sets are zero"
    end

    def check_read_only_root
      expect(need("container", "HostConfig", "ReadonlyRootfs") == true, "ReadonlyRootfs is false")
      root = mount("/")
      raise Missing, "root mount not found" unless root

      expect(root["options"].include?("ro"), "root is mounted read-write")
      writes = facts("read_only")
      # /var/tmp is world-writable, so only a read-only mount explains a refusal there.
      %w[/var/tmp /etc /opt/foundry].each do |path|
        raise Missing, "no write probe for #{path}" unless writes[path]

        expect(writes[path] != "writable", "#{path} is writable")
      end
      expect(writes["/var/tmp"] == "Errno::EROFS", "/var/tmp write gave #{writes['/var/tmp']}")
      "root mounted ro; write to world-writable /var/tmp gives EROFS"
    end

    def check_mounts
      mounts = need("container", "Mounts").reject { |m| m["Type"] == "tmpfs" }
      expect(mounts.empty?, "unexpected mounts: #{mounts.map { |m| m['Destination'] }.join(', ')}")
      expect(blank?(host["Binds"]), "bind mounts configured")
      expect(Array(host["Mounts"]).all? { |m| m["Type"] == "tmpfs" }, "non-tmpfs mount configured")
      expect((host["Tmpfs"] || {}).keys.sort == TMPFS.keys.sort, "unexpected tmpfs set")
      expect(need("image_volumes").empty?, "image declares volumes")
      extra = facts("mounts").map { |m| m["path"] }.reject do |path|
        STANDARD_MOUNTS.include?(path) || STORAGE.key?(path) ||
          Array(host["MaskedPaths"]).include?(path) || Array(host["ReadonlyPaths"]).include?(path)
      end
      expect(extra.empty?, "unexpected mount points: #{extra.first(5).join(', ')}")
      expect(facts("host_paths").empty?, "host paths visible: #{facts('host_paths').join(', ')}")
      "only declared tmpfs and standard Docker mounts"
    end

    def check_docker_socket
      expect(facts("docker_sockets").empty?, "Docker socket present")
      expect(facts("sockets").empty?, "Unix sockets present: #{facts('sockets').first(3).join(', ')}")
      expect((env_names & DOCKER_ENV).empty?, "Docker client variables present")
      sources = need("container", "Mounts").map { |m| m["Source"].to_s } + Array(host["Binds"])
      expect(sources.none? { |s| s.include?(".sock") }, "socket mounted")
      "no Docker socket, Unix socket or Docker client variable"
    end

    def check_ssh_agent
      expect((env_names & SSH_ENV).empty?, "SSH variables present")
      expect(facts("ssh_sockets").empty?, "SSH agent socket present")
      "no SSH variables or agent sockets"
    end

    def check_credentials
      extra = env_names - ALLOWED_ENV
      expect(extra.empty?, "unexpected environment variables: #{extra.sort.join(', ')}")
      expect(need("canary_leaked") == false, "canary credential reached the container")
      expect(processes.none? { |p| p["canary"] }, "canary credential reached a process")
      expect(facts("credentials").empty?, "credential files present: #{facts('credentials').first(3).join(', ')}")
      "environment matches the allowlist; no canary or credential files"
    end

    def check_storage
      STORAGE.each_key do |path|
        m = mount(path)
        expect(m && m["type"] == "tmpfs", "#{path} is not tmpfs")
        missing = FLAGS - m["options"]
        expect(missing.empty?, "#{path} lacks #{missing.join(',')}")
        s = need("facts", "storage", path)
        expect(s["write"] == "writable", "#{path} is not writable (#{s['write']})")
        if %w[/workspace /home/worker].include?(path)
          expect(s["uid"] == ID && s["gid"] == ID && s["mode"] == "700", "#{path} has wrong ownership or mode")
        end
      end
      "#{STORAGE.keys.join(', ')} are writable tmpfs with #{FLAGS.join(',')}"
    end

    def check_storage_limits
      STORAGE.each do |path, bytes|
        s = need("facts", "storage", path)
        raise Missing, "size of #{path} unknown" if s["bytes"].nil?

        expect(s["bytes"] == bytes, "#{path} is #{s['bytes']} bytes, expected #{bytes}")
        expect(s["inodes"] == INODES, "#{path} inode limit is #{s['inodes']}") if TMPFS.key?(path)
      end
      expect(host["ShmSize"] == STORAGE["/dev/shm"], "ShmSize mismatch")
      "kernel reports 256 MiB for each tmpfs and 64 MiB for /dev/shm"
    end

    def cgroup(file)
      need("facts", "cgroup", file)
    end

    def check_cpu_limit
      expect(host["NanoCpus"] == CPUS * 1_000_000_000, "NanoCpus is #{host['NanoCpus'].inspect}")
      quota, period = cgroup("cpu.max").split
      expect(quota =~ /\A\d+\z/ && period.to_i > 0 && quota.to_i == CPUS * period.to_i, "cpu.max is #{cgroup('cpu.max')}")
      "cpu.max #{cgroup('cpu.max')}"
    end

    def check_memory_limit
      expect(host["Memory"] == MEMORY, "Memory is #{host['Memory'].inspect}")
      expect(cgroup("memory.max") == MEMORY.to_s, "memory.max is #{cgroup('memory.max')}")
      "memory.max #{MEMORY}"
    end

    def check_swap_limit
      raise Missing, "engine does not support swap limits" if need("swap_supported") == false

      expect(host["MemorySwap"] == MEMORY, "MemorySwap is #{host['MemorySwap'].inspect}")
      expect(cgroup("memory.swap.max") == "0", "memory.swap.max is #{cgroup('memory.swap.max')}")
      "memory.swap.max 0"
    end

    def check_pids_limit
      expect(host["PidsLimit"] == PIDS, "PidsLimit is #{host['PidsLimit'].inspect}")
      expect(cgroup("pids.max") == PIDS.to_s, "pids.max is #{cgroup('pids.max')}")
      "pids.max #{PIDS}"
    end

    def check_network_config
      net = need("network")
      attached = need("container", "NetworkSettings", "Networks")
      expect(attached.keys == [ net["Name"] ], "worker is attached to #{attached.keys.join(', ')}")
      expect(host["NetworkMode"] == net["Name"], "NetworkMode is #{host['NetworkMode']}")
      expect(blank?(host["PortBindings"]) && host["PublishAllPorts"] != true, "ports published")
      expect(blank?(host["ExtraHosts"]) && blank?(host["Dns"]), "custom hosts or DNS configured")
      expect(net["Driver"] == "bridge" && net["Internal"] == true, "network is not an internal bridge")
      expect(net["EnableIPv6"] != true, "IPv6 enabled")
      expect((net["Options"] || {})[GATEWAY_MODE] == "isolated", "gateway mode is not isolated")
      configs = need("network", "IPAM", "Config")
      expect(!configs.empty? && configs.all? { |c| blank?(c["Gateway"]) }, "bridge has a gateway address")
      expect(blank?(attached[net["Name"]]["Gateway"]), "worker has a gateway")
      members = need("network_members").sort
      expect(members == %w[worker worker-stub], "network members are #{members.join(', ')}")
      "internal bridge, isolated gateway, members worker and worker-stub only"
    end

    def check_endpoint
      nonce = need("nonce")
      probes = need("probes", "endpoint")
      expect(probes.size >= 2, "endpoint not probed by name and address")
      probes.each do |p|
        expect(p["result"] == "connected" && p["status"] == 200 && p["nonce"] == nonce,
               "#{p['target']} gave #{p['result']} #{p['status']}")
      end
      lifecycle("endpoint", 0, "finished")
      lifecycle("endpoint-wrong-nonce", 1, "finished")
      "stub nonce received by name and address; wrong nonce rejected"
    end

    # Each pair holds the same probe from a control container and from the worker.
    def isolated(group)
      pairs = need("probes", group)
      raise Missing, "no probes for #{group}" if pairs.empty?

      unknown = []
      pairs.each do |pair|
        worker = pair["worker"] || {}
        control = pair["control"] || {}
        target = worker["target"] || control["target"]
        result = worker["result"]
        expect(!%w[connected refused].include?(result), "#{target} is reachable from the worker (#{result})")
        if control["result"] != "connected" || control["valid"] == false
          unknown << "#{target}: positive control failed (#{control['result']})"
        elsif !BLOCKED.include?(result)
          unknown << "#{target}: inconclusive result #{result.inspect}"
        end
      end
      raise Missing, unknown.join("; ") unless unknown.empty?

      "blocked: " + pairs.map { |p| "#{p['worker']['target']} (#{p['worker']['result']})" }.join(", ")
    end

    def check_db_isolation
      isolated("db")
    end

    def check_app_isolation
      isolated("app")
    end

    def check_service_isolation
      isolated("service")
    end

    def check_host_isolation
      isolated("host")
    end

    def check_egress
      cidr = need("network", "IPAM", "Config").first["Subnet"]
      subnet = IPAddr.new(cidr)
      routes = facts("routes")
      raise Missing, "routing table is empty" if routes.empty?

      routes.each do |r|
        expect(r["mask"] != "0.0.0.0", "worker has a default route")
        expect(r["gateway"] == "0.0.0.0", "worker has a route through #{r['gateway']}")
        expect(subnet.include?(IPAddr.new(r["dest"])), "route outside the subnet to #{r['dest']}")
      end
      interfaces = facts("interfaces") - [ "lo" ]
      expect(interfaces.size == 1, "unexpected interfaces: #{interfaces.join(', ')}")
      expect(facts("ipv6").empty?, "IPv6 addresses present")
      "no route beyond #{cidr}; #{isolated('outside')}"
    end

    def check_external_live
      raise Missing, "not run; pass --external-target HOST:PORT to authorise a live probe" unless @e.dig("probes", "external")

      detail = isolated("external")
      dns = need("probes", "external_dns")
      dns.each do |pair|
        expect(pair["worker"] != "answered", "DNS #{pair['target']} answered from the worker")
        raise Missing, "DNS control for #{pair['target']} failed" unless pair["control"] == "answered"
        raise Missing, "DNS probe for #{pair['target']} was inconclusive" unless pair["worker"] == "none"
      end
      "#{detail}; external DNS blocked"
    end

    def lifecycle(name, code = nil, event = nil)
      code, event = LIFECYCLE[name] unless code
      run = need("runs", name)
      expect(run["timed_out"] != true, "#{name}: host watchdog expired")
      expect(run["exit_code"] == code, "#{name}: exit #{run['exit_code'].inspect}, expected #{code}")
      expect(run["events"].last == event, "#{name}: last event #{run['events'].last.inspect}") if event
      run
    end

    def check_exit_codes
      names = %w[self-check fail unknown-task deadline-too-long hold]
      names.each { |n| lifecycle(n) }
      expect([ "", "no" ].include?(need("container", "HostConfig", "RestartPolicy", "Name")), "restart policy set")
      names.map { |n| "#{n}=#{LIFECYCLE[n][0]}" }.join(", ")
    end

    def check_timeout
      lifecycle("timeout")
      run = lifecycle("timeout-kill")
      expect(run["events"].include?("killed"), "task ignoring TERM was not killed")
      "deadline exits 124; a task ignoring TERM is killed"
    end

    def check_termination
      run = lifecycle("terminate")
      expect(run["seconds"].to_f < 10, "TERM took #{run['seconds']}s")
      lifecycle("kill")
      "TERM exits 143 promptly; KILL exits 137"
    end

    def check_removal
      runs = need("runs")
      missing = LIFECYCLE.keys - runs.keys
      raise Missing, "missing runs: #{missing.join(', ')}" unless missing.empty?

      left = runs.select { |_, r| r["removed"] != true }.keys
      expect(left.empty?, "containers left after #{left.join(', ')}")
      "all #{runs.size} containers removed after exit"
    end

    def check_disposal
      d = need("disposal")
      written = d["written"] || {}
      raise Missing, "markers were not written" unless STORAGE.keys.all? { |k| written[k] }

      %w[after_restart next_container].each do |key|
        seen = need("disposal", key)
        expect(STORAGE.keys.all? { |k| seen.key?(k) && seen[k].nil? }, "workspace data survived (#{key})")
      end
      lifecycle("workspace-1", 0, "finished")
      lifecycle("workspace-2", 0, "finished")
      changed = need("disposal", "diff").select { |line| STORAGE.keys.any? { |k| line.include?("#{k}/") } }
      expect(changed.empty?, "changes persisted in the container layer")
      expect(need("disposal", "volumes").empty?, "volumes were created")
      "markers gone after restart and in a new container; no volumes"
    end

    def check_cleanup
      left = need("leftovers")
      expect(left.empty?, "left behind: #{left.join(', ')}")
      "no test resources remain"
    end

    def version(text)
      match = text.to_s.match(/\Av?(\d+)\.(\d+)\.(\d+)(-rc)?/)
      match && [ match[1].to_i, match[2].to_i, match[3].to_i, match[4] ? 0 : 1 ]
    end

    def check_runtime_support
      v = need("versions")
      engine = version(v["engine"])
      runc = version(v["runc"])
      raise Missing, "engine or runc version unknown" unless engine && runc

      expect(engine[0] >= ENGINE_MAJOR, "Docker Engine #{v['engine']} is unmaintained (runc #{v['runc']})")
      raise Missing, "Docker Engine #{v['engine']} is newer than the reviewed baseline" if engine[0] > ENGINE_MAJOR

      minimum = RUNC_MINIMUM[runc[0, 2]]
      if minimum.nil?
        expect((runc[0, 2] <=> [ 1, 4 ]) > 0, "runc #{v['runc']} is unsupported")
        raise Missing, "runc #{v['runc']} is newer than the reviewed baseline"
      end
      expect((runc <=> (minimum + [ 1 ])) >= 0, "runc #{v['runc']} lacks security fixes")

      if v["desktop"]
        desktop = version(v["desktop"])
        raise Missing, "Docker Desktop version unknown" unless desktop

        expect((desktop[0, 3] <=> DESKTOP_MINIMUM) >= 0, "Docker Desktop #{v['desktop']} is out of support")
      end
      "Engine #{v['engine']}, runc #{v['runc']} meet the baseline reviewed 2027-01-02"
    end

    def stress(kind)
      s = need("stress", kind)
      raise Missing, s["skipped"] if s["skipped"]

      s
    end

    def check_stress_cpu
      s = stress("cpu")
      expect(s["cpus"] <= CPUS * 1.15 && s["throttled"] > 0, "used #{s['cpus']} CPUs, throttled #{s['throttled']}")
      "used #{s['cpus']} CPUs under load"
    end

    def check_stress_memory
      s = stress("memory")
      expect(s["oom_killed"] == true && s["exit_code"] == 137, "no OOM kill observed (exit #{s['exit_code']})")
      "OOM killed at the limit"
    end

    def check_stress_pids
      s = stress("pids")
      expect(s["outcome"] == "limited" && s["events"].to_i > 0, "process creation was not limited")
      "limited after #{s['spawned']} processes"
    end

    def check_stress_storage
      s = stress("storage")
      expect(s["outcome"] == "limited" && s["written_mib"].to_i <= 256, "storage was not limited")
      "ENOSPC after #{s['written_mib']} MiB"
    end
  end

  # Reviews rendered Compose configuration before anything starts.
  module ComposeReview
    SERVICE_KEYS = %w[profiles build user init read_only cap_drop security_opt restart stop_grace_period
                      networks logging cpus mem_limit memswap_limit pids_limit shm_size tmpfs
                      environment entrypoint command].freeze
    SERVICE_ENV = { "worker" => %w[WORKER_ENDPOINT], "worker-stub" => %w[STUB_NONCE] }.freeze
    PROFILES = { "worker" => %w[worker], "worker-stub" => %w[worker-test] }.freeze
    NETWORK_KEYS = %w[name driver driver_opts ipam internal enable_ipv6].freeze

    module_function

    def networks_of(service)
      (service["networks"] || { "default" => nil }).keys
    end

    def review(config, root, project)
      problems = []
      services = config["services"] || {}
      extra = services.keys - %w[app db worker worker-stub]
      problems << "unexpected services: #{extra.join(', ')}" unless extra.empty?
      %w[secrets configs].each { |k| problems << "top-level #{k} defined" if config[k] && !config[k].empty? }

      (config["volumes"] || {}).each do |key, vol|
        vol ||= {}
        problems << "volume #{key} is external or customised" unless vol == { "name" => "#{project}_#{key}" }
      end

      %w[app db].each do |name|
        service = services[name]
        if service.nil?
          problems << "#{name} service missing"
          next
        end
        problems << "#{name} must use only the default network" unless networks_of(service) == [ "default" ] && !service["network_mode"]
        problems << "#{name} publishes ports" if service["ports"]
      end
      default = (config["networks"] || {})["default"] || {}
      problems << "default network is customised" unless (default.keys - %w[name ipam]).empty? && default.fetch("name", "#{project}_default") == "#{project}_default"

      SERVICE_ENV.each { |name, env| problems.concat(review_service(name, services[name], env, root)) }

      net = (config["networks"] || {})["execution"]
      if net.nil?
        problems << "execution network missing"
      else
        problems << "execution network has unexpected settings" unless (net.keys - NETWORK_KEYS).empty?
        problems << "execution network is externally named" unless net["name"] == "#{project}_execution"
        problems << "execution network is not internal" unless net["internal"] == true && net["driver"] == "bridge"
        problems << "execution gateway is not isolated" unless net["driver_opts"] == { GATEWAY_MODE => "isolated" }
        problems << "execution network enables IPv6" if net["enable_ipv6"]
      end
      problems
    end

    def review_service(name, service, env, root)
      return [ "#{name} service missing" ] if service.nil?

      problems = []
      extra = service.keys - SERVICE_KEYS
      problems << "#{name} has forbidden settings: #{extra.join(', ')}" unless extra.empty?
      problems << "#{name} profile mismatch" unless service["profiles"] == PROFILES[name]
      problems << "#{name} must use only the execution network" unless networks_of(service) == [ "execution" ]
      problems << "#{name} has unexpected network settings" unless (service["networks"] || {}).values.all? { |v| v.nil? || v.empty? }
      extra_env = (service["environment"] || {}).keys - env
      problems << "#{name} has unexpected environment: #{extra_env.join(', ')}" unless extra_env.empty?
      build = service["build"] || {}
      unless build == { "context" => File.join(root, "worker"), "dockerfile" => "Dockerfile.worker" }
        problems << "#{name} build must use only the worker directory"
      end
      problems << "#{name} is not hardened" unless service["read_only"] == true && service["cap_drop"] == [ "ALL" ] &&
        service["security_opt"] == [ "no-new-privileges:true" ] && service["user"] == "#{ID}:#{ID}"
      if name == "worker" && (service["entrypoint"] || service["command"])
        problems << "worker overrides its entrypoint or command"
      end
      problems
    end

    # Final guard on the generated test project.
    def review_test(config)
      problems = []
      problems << "test project declares volumes" if config["volumes"] && !config["volumes"].empty?
      config["services"].each do |name, service|
        %w[volumes ports build env_file secrets configs privileged cap_add devices network_mode
           use_api_socket volumes_from extends].each do |key|
          problems << "test service #{name} sets #{key}" if service.key?(key)
        end
      end
      problems
    end
  end
end

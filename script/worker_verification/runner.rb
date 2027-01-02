require "fileutils"
require "json"
require "securerandom"
require "socket"
require "tempfile"
require "time"
require "tmpdir"
require_relative "checks"

module WorkerVerification
  class Abort < StandardError; end

  Result = Struct.new(:code, :out, :err, :timed_out) do
    def ok?
      code == 0 && !timed_out
    end
  end

  # Runs host commands with a fixed environment and a hard timeout.
  class Shell
    def initialize(env)
      @env = env
    end

    def run(*argv, timeout: 60, env: {})
      Tempfile.create("foundry-out") do |out|
        Tempfile.create("foundry-err") do |err|
          pid = Process.spawn(@env.merge(env), [ argv[0], argv[0] ], *argv[1..-1],
                              unsetenv_others: true, in: File::NULL, out: out.path, err: err.path, pgroup: true)
          waiter = Process.detach(pid)
          timed_out = waiter.join(timeout).nil?
          terminate(pid, waiter) if timed_out
          status = waiter.value
          code = status.exitstatus || 128 + status.termsig.to_i
          Result.new(code, File.read(out.path), File.read(err.path), timed_out)
        end
      end
    rescue Errno::ENOENT
      Result.new(127, "", "#{argv[0]} not found", false)
    end

    private

    def terminate(pid, waiter)
      Process.kill("TERM", -pid)
      Process.kill("KILL", -pid) unless waiter.join(5)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    end
  end

  # A throwaway HTTP listener on the host, used to test host reachability.
  class HostListener
    attr_reader :port

    def initialize(address, nonce)
      @server = TCPServer.new(address, 0)
      @port = @server.addr[1]
      body = JSON.generate("nonce" => nonce)
      reply = "HTTP/1.0 200 OK\r\nContent-Length: #{body.bytesize}\r\n\r\n#{body}"
      @thread = Thread.new do
        loop do
          client = @server.accept
          begin
            client.readpartial(4096) if IO.select([ client ], nil, nil, 1)
            client.write(reply)
          rescue IOError, SystemCallError
            nil
          ensure
            client.close
          end
        end
      end
    end

    def close
      @thread.kill
      @server.close
    end
  end

  class Runner
    PREFIX = "foundry-verify-".freeze
    LABEL = "com.docker.compose.project".freeze
    CANARIES = %w[GH_TOKEN GITHUB_TOKEN OPENAI_API_KEY ANTHROPIC_API_KEY OPENCODE_API_KEY PGPASSWORD
                  POSTGRES_PASSWORD DATABASE_URL RAILS_MASTER_KEY AWS_SECRET_ACCESS_KEY SSH_AUTH_SOCK].freeze
    PASSED_ENV = %w[PATH HOME TMPDIR DOCKER_CONFIG XDG_RUNTIME_DIR].freeze
    PROBE = [ "ruby", "/opt/foundry/probe.rb" ].freeze
    OVERALL_LIMIT = 900

    def self.local_endpoint?(endpoint)
      endpoint.to_s.match?(%r{\Aunix:///[^\s]+\z})
    end

    # Builds the disposable project from the reviewed configuration. The real `app` is
    # replaced by a stand-in, and `db` keeps its data in memory.
    def self.test_config(config, image, nonce)
      services = config["services"]
      worker = services["worker"].reject { |k, v| k == "build" || v.nil? }.merge("image" => image, "pull_policy" => "never")
      stub = services["worker-stub"].reject { |k, v| k == "build" || v.nil? }
                                    .merge("image" => image, "pull_policy" => "never", "environment" => { "STUB_NONCE" => nonce })
      stand_in = lambda do |port, networks, profiles|
        s = stub.reject { |k, _| k == "profiles" }
                .merge("environment" => { "STUB_NONCE" => nonce, "STUB_PORT" => port.to_s },
                       "networks" => networks.map { |n| [ n, {} ] }.to_h)
        s["profiles"] = profiles if profiles
        s
      end
      execution = config["networks"]["execution"].reject { |k, v| k == "name" || (k == "ipam" && v.empty?) }
      {
        "services" => {
          "worker" => worker,
          "worker-stub" => stub,
          "app" => stand_in.call(3000, %w[default outside], nil),
          "db" => {
            "image" => services["db"]["image"],
            "environment" => { "POSTGRES_USER" => "verify", "POSTGRES_PASSWORD" => "verify-#{nonce}", "POSTGRES_DB" => "verify" },
            "tmpfs" => [ "/var/lib/postgresql/data:rw,size=256m" ],
            "networks" => { "default" => {} },
            "healthcheck" => { "test" => [ "CMD", "pg_isready", "-h", "127.0.0.1", "-U", "verify" ],
                               "interval" => "2s", "timeout" => "3s", "retries" => 30 }
          },
          "bystander" => stand_in.call(8080, %w[default], %w[worker-test]),
          "outside" => stand_in.call(8080, %w[outside], %w[worker-test])
        },
        "networks" => { "execution" => execution, "outside" => { "driver" => "bridge" } }
      }
    end

    def initialize(root, stress: false, external: nil, out: $stdout)
      @root = File.realpath(root)
      @stress = stress
      @external = external
      @out = out
      @nonce = SecureRandom.hex(8)
      @canary = "canary-#{SecureRandom.hex(12)}"
      @project = "#{PREFIX}#{Time.now.utc.strftime('%Y%m%d%H%M%S')}-#{SecureRandom.hex(3)}"
      @image = "#{@project}-worker:test"
      @evidence = { "nonce" => @nonce, "runs" => {}, "probes" => {} }
      @errors = []
      @owned = false
      @started = Time.now.utc
      env = PASSED_ENV.select { |k| ENV[k] }.map { |k| [ k, ENV[k] ] }.to_h
      @base_env = env.merge("COMPOSE_ANSI" => "never", "COMPOSE_PROGRESS" => "quiet")
      @shell = Shell.new(@base_env)
    end

    def required
      list = []
      list << "external_live" if @external
      list.concat(OPTIONAL.keys.grep(/\Astress_/)) if @stress
      list
    end

    def call
      @git = git_state
      begin
        @tmp = Dir.mktmpdir("foundry-verify")
        execute
      rescue Abort => e
        @errors << e.message
      rescue Interrupt, SignalException
        @errors << "interrupted"
      rescue StandardError => e
        @errors << "unexpected error: #{e.class}: #{e.message}"
      ensure
        @listener.close if @listener
        cleanup if @owned
        FileUtils.remove_entry(@tmp) if @tmp && File.directory?(@tmp)
      end
      finish
    end

    private

    def say(text)
      @out.puts(text)
      @out.flush
    end

    def execute
      raise Abort, "run this on the host, not inside a container" if File.exist?("/.dockerenv")

      connect_docker
      review_compose
      raise Abort, "project #{@project} already exists" unless owned_resources.empty?

      @owned = true
      say "Verifying worker in #{@project}"
      build_image
      start_services
      inspect_worker
      probe_network
      run_lifecycle
      check_disposal
      run_stress if @stress
    end

    def docker(*args, timeout: 60, env: {})
      raise Abort, "overall time limit exceeded" if !@cleaning && Time.now.utc - @started > OVERALL_LIMIT

      @shell.run("docker", *args, timeout: timeout, env: env)
    end

    def docker!(*args, timeout: 60)
      result = docker(*args, timeout: timeout)
      raise Abort, "docker #{args.first(2).join(' ')} failed: #{brief(result)}" unless result.ok?

      result.out
    end

    def brief(result)
      return "timed out" if result.timed_out

      result.err.lines.last(3).join(" ").strip[0, 400]
    end

    def json(*args, timeout: 60)
      JSON.parse(docker!(*args, timeout: timeout))
    end

    def inspect_one(kind, id)
      json(kind, "inspect", id).first
    end

    # Accepts only a local Unix socket, then pins every later command to it.
    def connect_docker
      endpoint = ENV["DOCKER_HOST"].to_s
      if endpoint.empty?
        context = ENV["DOCKER_CONTEXT"].to_s
        context = docker!("context", "show").strip if context.empty?
        endpoint = json("context", "inspect", context).first.dig("Endpoints", "docker", "Host").to_s
      end
      raise Abort, "refusing a non-local Docker endpoint" unless self.class.local_endpoint?(endpoint)
      raise Abort, "Docker socket not found" unless File.socket?(endpoint.sub("unix://", ""))

      @shell = Shell.new(@base_env.merge("DOCKER_HOST" => endpoint))
      version = json("version", "--format", "{{json .}}")
      @info = json("info", "--format", "{{json .}}")
      raise Abort, "Docker engine is not Linux" unless @info["OSType"] == "linux"

      server = version["Server"] || {}
      components = (server["Components"] || []).map { |c| [ c["Name"], c["Version"] ] }.to_h
      platform = server.dig("Platform", "Name").to_s
      @desktop = @info["OperatingSystem"].to_s.include?("Docker Desktop")
      @evidence["versions"] = {
        "client" => version.dig("Client", "Version"),
        "engine" => server["Version"],
        "api" => server["ApiVersion"],
        "compose" => docker!("compose", "version", "--short").strip,
        "containerd" => components["containerd"],
        "runc" => components["runc"],
        "platform" => platform,
        "desktop" => @desktop ? platform[/Docker Desktop (\S+)/, 1].to_s : nil,
        "os" => @info["OperatingSystem"],
        "kernel" => @info["KernelVersion"],
        "architecture" => @info["Architecture"],
        "cgroup" => @info["CgroupVersion"],
        "firewall" => @info.dig("FirewallBackend", "Driver"),
        "security_options" => @info["SecurityOptions"]
      }
      @evidence["swap_supported"] = @info["SwapLimit"] == true
    end

    def canary_env
      CANARIES.map { |k| [ k, @canary ] }.to_h
    end

    def compose_base(file)
      [ "compose", "--project-name", @project, "--project-directory", @root, "--env-file", File::NULL, "-f", file ]
    end

    def compose(*args, timeout: 90)
      docker(*compose_base(@file), *args, timeout: timeout, env: canary_env)
    end

    def compose!(*args, timeout: 90)
      result = compose(*args, timeout: timeout)
      raise Abort, "docker compose #{args.first} failed: #{brief(result)}" unless result.ok?

      result.out
    end

    def review_compose
      source = compose_base(File.join(@root, "compose.yaml"))
      @evidence["default_services"] = docker!(*source, "config", "--services").split
      # Canaries in the environment expose any inherited secret during review.
      rendered = docker(*source, "--profile", "*", "config", "--format", "json", env: canary_env)
      raise Abort, "cannot render compose.yaml: #{brief(rendered)}" unless rendered.ok?

      config = JSON.parse(rendered.out)
      problems = ComposeReview.review(config, @root, @project)
      %w[worker worker-stub].each do |name|
        problems << "#{name} inherits host environment" if JSON.generate((config["services"] || {})[name]).include?(@canary)
      end
      if problems.empty?
        test = self.class.test_config(config, @image, @nonce)
        problems.concat(ComposeReview.review_test(test))
        @file = File.join(@tmp, "compose.json")
        File.write(@file, JSON.generate(test))
      end
      @evidence["compose_problems"] = problems
      raise Abort, "Compose configuration rejected before starting anything" unless problems.empty?
    end

    def build_image
      say "Building worker image"
      context = File.join(@root, "worker")
      docker!("build", "--quiet", "-t", @image, "-f", File.join(context, "Dockerfile.worker"), context, timeout: 600)
      image = inspect_one("image", @image)
      @image_info = {
        "id" => image["Id"], "tag" => @image, "os" => image["Os"], "architecture" => image["Architecture"],
        "size_bytes" => image["Size"],
        "base" => File.read(File.join(context, "Dockerfile.worker"))[/^FROM\s+(\S+)/, 1]
      }
      @evidence["image_volumes"] = (image.dig("Config", "Volumes") || {}).keys
    end

    def containers
      docker!("ps", "-a", "--no-trunc", "--filter", "label=#{LABEL}=#{@project}", "--format", "{{.ID}}").split
    end

    def services
      containers.map { |id| inspect_one("container", id) }
                .map { |c| [ c.dig("Config", "Labels", "com.docker.compose.service"), c ] }.to_h
    end

    def start_services
      say "Starting test services"
      compose!("up", "-d", "--wait", "--wait-timeout", "90", timeout: 180)
      @evidence["default_started"] = services.keys
      compose!("--profile", "worker-test", "up", "-d", "--wait", "--wait-timeout", "60", timeout: 120)
      @services = services
      @control = @services.fetch("app")["Id"]
    end

    def address(service, network)
      ip = @services.fetch(service).dig("NetworkSettings", "Networks", "#{@project}_#{network}", "IPAddress").to_s
      raise Abort, "#{service} has no address on #{network}" if ip.empty?

      ip
    end

    def start_detached(name, *task, rm: true)
      args = [ "run", "-d", "--no-deps", "-T", "--name", "#{@project}-#{name}" ]
      args << "--rm" if rm
      compose!(*args, "worker", *task).lines.last.strip
    end

    def probe(id, *args, timeout: 90)
      json("exec", id, *PROBE, *args, timeout: timeout)
    end

    def inspect_worker
      say "Inspecting a running worker"
      @worker = start_detached("inspect", "--deadline", "300", "hold")
      wait_for_event(@worker, "started")
      container = inspect_one("container", @worker)
      @evidence["canary_leaked"] = JSON.generate(container).include?(@canary)
      @evidence["container"] = container
      @evidence["facts"] = probe(@worker, "facts", @canary)
      network = inspect_one("network", "#{@project}_execution")
      @evidence["network"] = network
      by_id = containers.map { |id| [ id, inspect_one("container", id).dig("Config", "Labels", "com.docker.compose.service") ] }.to_h
      @evidence["network_members"] = (network["Containers"] || {}).keys.map { |id| by_id[id] || "unknown" }
    end

    def pairs(targets)
      control = probe(@control, "connect", *targets)
      worker = probe(@worker, "connect", *targets)
      control.zip(worker).map do |c, w|
        kind = c["target"].split(",").first
        c["valid"] = c["postgres"] == true if kind == "postgres"
        c["valid"] = c["nonce"] == @nonce if kind == "http"
        { "control" => c, "worker" => w }
      end
    end

    def probe_network
      say "Probing network isolation"
      probes = @evidence["probes"]
      stub = address("worker-stub", "execution")
      probes["endpoint"] = probe(@worker, "connect", "http,worker-stub,8080", "http,#{stub},8080")
      probes["db"] = pairs([ "postgres,#{address('db', 'default')},5432" ])
      probes["app"] = pairs([ "http,#{address('app', 'default')},3000" ])
      probes["service"] = pairs([ "http,#{address('bystander', 'default')},8080" ])
      probes["outside"] = pairs([ "http,#{address('outside', 'outside')},8080" ])
      # Names must not resolve either. This supports, and never replaces, the address probes.
      @evidence["names_from_worker"] = probe(@worker, "resolve", "db", "app", "bystander", "outside")
      { "db" => "db", "app" => "app", "service" => "bystander", "outside" => "outside" }.each do |group, name|
        next if @evidence["names_from_worker"][name].empty?

        probes[group] << { "control" => { "result" => "connected" },
                           "worker" => { "target" => "dns,#{name}", "result" => "connected" } }
      end
      probes["host"] = host_probes
      external_probes if @external
    end

    def host_probes
      if @desktop
        @listener = HostListener.new("127.0.0.1", @nonce)
        names = probe(@control, "resolve", "host.docker.internal", "http.docker.internal")
        host_ip = names["host.docker.internal"].first
        return [ { "control" => { "target" => "host.docker.internal", "result" => "unresolved" }, "worker" => {} } ] unless host_ip

        result = pairs([ "http,#{host_ip},#{@listener.port}" ])
        # Docker Desktop's own proxy is a service inside its VM.
        proxy = names["http.docker.internal"].first
        if proxy
          extra = pairs([ "tcp,#{proxy},3128" ]).first
          result << extra if extra["control"]["result"] == "connected" || extra["worker"]["result"] == "connected"
        end
        result
      else
        gateway = inspect_one("network", "#{@project}_default").dig("IPAM", "Config", 0, "Gateway").to_s
        begin
          @listener = HostListener.new(gateway, @nonce)
        rescue SystemCallError, SocketError
          return [ { "control" => { "target" => "host gateway", "result" => "no listener" }, "worker" => {} } ]
        end
        pairs([ "http,#{gateway},#{@listener.port}" ])
      end
    end

    def external_probes
      host, port = @external.split(":")
      ip = probe(@control, "resolve", host)[host].first
      @evidence["probes"]["external"] = ip ? pairs([ "tcp,#{ip},#{port}" ]) : []
      return unless ip

      target = "127.0.0.11,#{host}"
      @evidence["probes"]["external_dns"] = [ {
        "target" => target,
        "control" => probe(@control, "dns", target)[target],
        "worker" => probe(@worker, "dns", target)[target]
      } ]
    end

    def events(text)
      text.lines.map do |line|
        begin
          JSON.parse(line)["event"]
        rescue JSON::ParserError, TypeError, NoMethodError
          nil
        end
      end.compact
    end

    def wait_for_event(id, event)
      50.times do
        return if events(docker("logs", id).out).include?(event)

        sleep 0.2
      end
      raise Abort, "worker did not report #{event}"
    end

    def gone?(name)
      50.times do
        return true if docker!("ps", "-aq", "--filter", "name=^#{name}$").strip.empty?

        sleep 0.2
      end
      false
    end

    def foreground(key, *task, env: [], limit: 45)
      name = "#{@project}-#{key}"
      args = [ "run", "--rm", "--no-deps", "-T", "--name", name ] + env.flat_map { |e| [ "-e", e ] }
      result = compose(*args, "worker", *task, timeout: limit)
      @evidence["runs"][key] = { "exit_code" => result.code, "timed_out" => result.timed_out,
                                 "events" => events(result.out), "removed" => gone?(name) }
    end

    # Runs attached in the background so the output and exit code survive removal.
    def signalled(key, *command)
      name = "#{@project}-#{key}"
      thread = Thread.new { compose("run", "--rm", "--no-deps", "-T", "--name", name, "worker", "hold", timeout: 60) }
      wait_for_event(name, "started")
      began = Time.now
      docker!(*command, name)
      seconds = (Time.now - began).round(1)
      result = thread.value
      @evidence["runs"][key] = { "exit_code" => result.code, "timed_out" => result.timed_out, "seconds" => seconds,
                                 "events" => events(result.out), "removed" => gone?(name) }
    end

    def run_lifecycle
      say "Checking lifecycle"
      docker!("rm", "-f", @worker)
      foreground("self-check")
      foreground("endpoint", "endpoint", env: [ "WORKER_EXPECT_NONCE=#{@nonce}" ])
      foreground("endpoint-wrong-nonce", "endpoint", env: [ "WORKER_EXPECT_NONCE=wrong" ])
      foreground("workspace-1", "workspace")
      foreground("workspace-2", "workspace")
      foreground("fail", "fail")
      foreground("unknown-task", "sh")
      foreground("deadline-too-long", "--deadline", "301", "hold")
      foreground("hold", "hold", "1")
      foreground("timeout", "--deadline", "2", "hold")
      foreground("timeout-kill", "--deadline", "2", "hang")
      signalled("terminate", "stop")
      signalled("kill", "kill")
    end

    def check_disposal
      id = start_detached("disposal", "hold", rm: false)
      wait_for_event(id, "started")
      written = probe(id, "mark", @nonce)
      docker!("stop", "-t", "5", id)
      diff = docker!("diff", id).lines.map(&:strip)
      docker!("start", id)
      after = probe(id, "markers")
      docker!("rm", "-f", id)
      other = start_detached("disposal-next", "hold")
      wait_for_event(other, "started")
      fresh = probe(other, "markers")
      docker!("rm", "-f", other)
      @evidence["disposal"] = { "written" => written, "after_restart" => after, "next_container" => fresh,
                                "diff" => diff, "volumes" => owned("volume") }
    end

    def run_stress
      say "Running optional stress tests"
      stress = @evidence["stress"] = {}
      id = start_detached("stress", "--deadline", "120", "hold")
      wait_for_event(id, "started")
      stress["cpu"] = @info["NCPU"].to_i > CPUS ? stress_probe(id, "cpu") : { "skipped" => "needs more than #{CPUS} CPUs" }
      stress["storage"] = stress_probe(id, "storage")
      stress["pids"] = stress_probe(id, "pids")
      docker!("rm", "-f", id)
      if @info["MemTotal"].to_i < MEMORY * 2
        stress["memory"] = { "skipped" => "needs at least 4 GiB of Docker memory" }
        return
      end
      id = docker!("run", "-d", "--label", "#{LABEL}=#{@project}", "--network", "none", "--read-only",
                   "--cap-drop", "ALL", "--security-opt", "no-new-privileges:true", "--memory", "2g",
                   "--memory-swap", "2g", "--pids-limit", "64", "--entrypoint", "ruby", @image,
                   "/opt/foundry/probe.rb", "stress", "memory").strip
      docker!("wait", id, timeout: 120)
      state = inspect_one("container", id)["State"]
      stress["memory"] = { "oom_killed" => state["OOMKilled"], "exit_code" => state["ExitCode"] }
      docker!("rm", "-f", id)
    end

    def stress_probe(id, kind)
      probe(id, "stress", kind, timeout: 60)
    rescue Abort, JSON::ParserError => e
      { "skipped" => "stress test did not finish: #{e.message}" }
    end

    def owned(kind)
      filter = [ "--filter", "label=#{LABEL}=#{@project}" ]
      case kind
      when "container" then docker!("ps", "-aq", "--no-trunc", *filter).split
      when "network" then docker!("network", "ls", "-q", "--no-trunc", *filter).split
      when "volume" then docker!("volume", "ls", "-q", *filter).split
      end
    end

    def owned_resources
      images = docker!("image", "ls", "-q", @image).split
      %w[container network volume].flat_map { |k| owned(k) } + images
    end

    # Removes only resources carrying this run's unique project label, one at a time.
    def cleanup
      @cleaning = true
      return unless @project.start_with?(PREFIX) && @project =~ /\Afoundry-verify-\d{14}-\h{6}\z/

      say "Cleaning up"
      owned("container").each { |id| remove("container", id, [ "rm", "-f", "-v", id ]) }
      owned("network").each { |id| remove("network", id, [ "network", "rm", id ]) }
      owned("volume").each { |id| remove("volume", id, [ "volume", "rm", id ]) }
      docker("image", "rm", @image) unless docker("image", "ls", "-q", @image).out.strip.empty?
      @evidence["leftovers"] = owned_resources
    rescue Abort, JSON::ParserError => e
      @errors << "cleanup incomplete: #{e.message}"
    end

    def remove(kind, id, command)
      result = docker(kind, "inspect", id)
      return unless result.ok?

      data = JSON.parse(result.out).first
      labels = kind == "container" ? data.dig("Config", "Labels") : data["Labels"]
      docker(*command) if labels && labels[LABEL] == @project
    end

    def git_state
      commit = @shell.run("git", "-C", @root, "rev-parse", "HEAD")
      status = @shell.run("git", "-C", @root, "status", "--porcelain")
      branch = @shell.run("git", "-C", @root, "rev-parse", "--abbrev-ref", "HEAD")
      {
        "commit" => commit.ok? ? commit.out.strip : nil,
        "branch" => branch.ok? ? branch.out.strip : nil,
        "dirty" => status.ok? ? !status.out.strip.empty? : nil,
        "changed_files" => status.ok? ? status.out.lines.size : nil
      }
    end

    def finish
      results = Evaluator.new(@evidence, required: required).results
      verdict = Evaluator.verdict(results)
      verdict = UNVERIFIED if verdict == PASS && !@errors.empty?
      controls = results.reject { |r| r["id"] == "runtime_support" }
      pick = ->(status) { results.select { |r| r["mandatory"] && r["status"] == status }.map { |r| r["id"] } }
      report = {
        "timestamp" => @started.iso8601,
        "duration_seconds" => (Time.now.utc - @started).round,
        "project" => @project,
        "git" => @git,
        "docker" => @evidence["versions"],
        "image" => @image_info,
        "options" => { "stress" => @stress, "external_target" => @external },
        "verdict" => verdict,
        "controls_verdict" => Evaluator.verdict(controls),
        "mandatory_failures" => pick.call(FAIL),
        "mandatory_unverified" => pick.call(UNVERIFIED),
        "errors" => @errors,
        "checks" => results,
        "evidence" => @evidence.select { |k, _| %w[runs probes disposal stress names_from_worker].include?(k) }
      }
      dir = File.join(@root, ".agent-artifacts", "worker-verification")
      FileUtils.mkdir_p(dir)
      path = File.join(dir, "#{@project}.json")
      File.write(path, JSON.pretty_generate(report).gsub(@canary, "[redacted]") + "\n")

      results.each { |r| say format("%-10s %-18s %s%s", r["status"], r["id"], r["mandatory"] ? "" : "(optional) ", r["detail"]) }
      @errors.each { |e| say "ERROR: #{e}" }
      say "Controls: #{report['controls_verdict']}  Overall: #{verdict}"
      say "Report: #{path}"
      { PASS => 0, FAIL => 1 }.fetch(verdict, 2)
    end
  end
end

require "find"
require "open3"
require "resolv"
require_relative "common"

# Gathers facts inside a container for script/verify-worker, which judges them on the host.
# It is reachable only through `docker exec`, never as a worker task. Environment values
# are never printed.
module WorkerProbe
  WRITABLE = %w[/workspace /home/worker /tmp /dev/shm].freeze
  READ_ONLY = %w[/var/tmp /etc /opt/foundry].freeze
  CGROUP = "/sys/fs/cgroup".freeze
  CGROUP_FILES = %w[cpu.max memory.max memory.swap.max pids.max].freeze
  MARKER = ".foundry-marker".freeze

  DOCKER_SOCKETS = %w[/var/run/docker.sock /run/docker.sock /run/containerd/containerd.sock
                      /run/host-services /var/run/docker].freeze
  SSH_SOCKETS = %w[/run/host-services/ssh-auth.sock /ssh-agent /run/ssh-agent].freeze
  HOST_PATHS = %w[/workspaces /Users /host_mnt /run/desktop/mnt /run/secrets /mnt/host].freeze
  CREDENTIAL_NAMES = %w[.gitconfig .git-credentials .netrc .npmrc .pgpass .ssh .aws .gnupg .docker
                        .kube .env auth.json opencode.db hosts.yml master.key credentials.json
                        id_rsa id_ed25519].freeze
  SEARCH_ROOTS = %w[/home /root /workspace /tmp /opt /srv /mnt /run /var/tmp /etc/ssh].freeze

  module_function

  def main(argv)
    command, *args = argv
    result =
      case command
      when "facts" then facts(args.first)
      when "connect" then args.map { |target| connect(target) }
      when "resolve" then args.to_h { |name| [ name, resolve(name) ] }
      when "dns" then args.to_h { |target| [ target, dns_query(target) ] }
      when "mark" then mark(args.first)
      when "markers" then markers
      when "stress" then stress(args.first)
      else abort "unknown probe"
      end
    puts JSON.generate(result)
  end

  def facts(canary)
    processes = Dir.glob("/proc/[0-9]*").filter_map { |dir| process_facts(File.basename(dir), canary) }
    found = search
    {
      "processes" => processes,
      "mounts" => WorkerCommon.mounts.map { |mount| mount.except("super_options") },
      "storage" => WRITABLE.to_h { |path| [ path, storage(path) ] },
      "read_only" => READ_ONLY.to_h { |path| [ path, write_attempt(path) ] },
      "cgroup" => CGROUP_FILES.to_h { |file| [ file, read_or_nil("#{CGROUP}/#{file}") ] },
      "docker_sockets" => DOCKER_SOCKETS.select { |path| present?(path) },
      "ssh_sockets" => SSH_SOCKETS.select { |path| present?(path) } + found[:sockets].grep(/ssh|agent/i),
      "sockets" => found[:sockets],
      "host_paths" => HOST_PATHS.select { |path| present?(path) },
      "credentials" => found[:credentials],
      "setuid" => setuid_files,
      "routes" => routes,
      "interfaces" => Socket.getifaddrs.select { |i| i.addr&.ip? }.map(&:name).uniq.sort,
      "ipv6" => Socket.getifaddrs.filter_map { |i| i.addr.ip_address if i.addr&.ipv6? && !i.addr.ipv6_loopback? }
    }
  end

  def process_facts(pid, canary)
    status = WorkerCommon.status(pid)
    return if status["State"].to_s.start_with?("Z")

    env = read_or_nil("/proc/#{pid}/environ")
    {
      "pid" => pid.to_i,
      "name" => status["Name"],
      "uid" => status["Uid"].to_s.split.map(&:to_i),
      "gid" => status["Gid"].to_s.split.map(&:to_i),
      "groups" => status["Groups"].to_s.split.map(&:to_i),
      "caps" => WorkerCommon::CAPABILITY_SETS.to_h { |set| [ set, status[set] ] },
      "no_new_privs" => status["NoNewPrivs"],
      "seccomp" => status["Seccomp"],
      "env" => env&.split("\0")&.map { |pair| pair.split("=", 2).first },
      "canary" => !canary.to_s.empty? && env.to_s.include?(canary)
    }
  rescue Errno::ENOENT, Errno::ESRCH
    nil
  end

  def read_or_nil(path)
    File.read(path).strip
  rescue SystemCallError
    nil
  end

  def present?(path)
    File.exist?(path) || File.symlink?(path)
  end

  def write_attempt(dir)
    path = File.join(dir, ".foundry-probe-#{Process.pid}")
    File.write(path, "probe")
    content = File.read(path)
    File.delete(path)
    content == "probe" ? "writable" : "mismatch"
  rescue SystemCallError => e
    e.class.name
  end

  def storage(path)
    out, status = Open3.capture2e("stat", "-f", "-c", "%S %b %c", path)
    block, blocks, inodes = out.split.map(&:to_i)
    stat = File.stat(path)
    { "write" => write_attempt(path), "bytes" => (block * blocks if status.success?),
      "inodes" => (inodes if status.success?), "uid" => stat.uid, "gid" => stat.gid,
      "mode" => format("%o", stat.mode & 0o7777) }
  rescue SystemCallError => e
    { "write" => e.class.name }
  end

  def search
    found = { sockets: [], credentials: [] }
    SEARCH_ROOTS.select { |root| File.directory?(root) }.each do |root|
      Find.find(root) do |path|
        stat = File.lstat(path)
        found[:sockets] << path if stat.socket?
        found[:credentials] << path if CREDENTIAL_NAMES.include?(File.basename(path))
      rescue SystemCallError
        next
      end
    rescue SystemCallError
      next
    end
    found
  end

  def setuid_files
    out, = Open3.capture2e("find", "/usr", "/bin", "/sbin", "-xdev", "-type", "f", "-perm", "/6000")
    out.lines.map(&:strip).select { |line| line.start_with?("/") }
  end

  def routes
    File.readlines("/proc/net/route", chomp: true).drop(1).map do |line|
      iface, dest, gateway, _flags, _ref, _use, _metric, mask = line.split
      { "iface" => iface, "dest" => hex_ip(dest), "gateway" => hex_ip(gateway), "mask" => hex_ip(mask) }
    end
  end

  def hex_ip(hex)
    [ hex.to_i(16) ].pack("L").unpack("C4").join(".")
  end

  # target is "kind,host,port". kind is tcp, http or postgres.
  def connect(target)
    kind, host, port = target.split(",")
    port = Integer(port)
    result = { "target" => target, "result" => WorkerCommon.tcp_connect(host, port) }
    return result unless result["result"] == "connected"

    case kind
    when "http"
      code, body = WorkerCommon.http_get(host, port)
      result["status"] = code
      result["nonce"] = JSON.parse(body)["nonce"]
    when "postgres"
      # An SSLRequest must be answered with S or N by a real PostgreSQL server.
      reply = Timeout.timeout(3) do
        Socket.tcp(host, port) do |socket|
          socket.write([ 8, 80_877_103 ].pack("NN"))
          socket.read(1)
        end
      end
      result["postgres"] = %w[S N].include?(reply)
    end
    result
  rescue StandardError => e
    (result || { "target" => target, "result" => "error" }).merge("error" => e.class.name)
  end

  def resolve(name)
    Timeout.timeout(5) { Addrinfo.getaddrinfo(name, nil, :INET, :STREAM).map(&:ip_address).uniq }
  rescue SocketError, Timeout::Error
    []
  end

  # target is "server,name". Reports whether the server returned an address.
  def dns_query(target)
    server, name = target.split(",")
    resolver = Resolv::DNS.new(nameserver: [ server ])
    resolver.timeouts = 2
    resolver.getresources(Resolv::DNS::Name.create("#{name}."), Resolv::DNS::Resource::IN::A).empty? ? "none" : "answered"
  rescue StandardError => e
    "error:#{e.class}"
  end

  def mark(value)
    WRITABLE.each { |dir| File.write(File.join(dir, MARKER), value) }
    markers
  end

  def markers
    WRITABLE.to_h { |dir| [ dir, read_or_nil(File.join(dir, MARKER)) ] }
  end

  # Optional stress tests. Each is bounded and runs only with --stress.
  def stress(kind)
    case kind
    when "cpu" then stress_cpu
    when "pids" then stress_pids
    when "storage" then stress_storage
    when "memory" then stress_memory
    else abort "unknown stress test"
    end
  end

  def cgroup_stat(file, key)
    File.readlines("#{CGROUP}/#{file}").map(&:split).to_h.fetch(key).to_i
  end

  def stress_cpu
    before = [ cgroup_stat("cpu.stat", "usage_usec"), cgroup_stat("cpu.stat", "nr_throttled"), WorkerCommon.now ]
    pids = Array.new(4) do
      fork do
        finish = WorkerCommon.now + 4
        nil while WorkerCommon.now < finish
        exit!(0)
      end
    end
    pids.each { |pid| Process.wait(pid) }
    elapsed = WorkerCommon.now - before[2]
    { "cpus" => ((cgroup_stat("cpu.stat", "usage_usec") - before[0]) / 1_000_000.0 / elapsed).round(2),
      "throttled" => cgroup_stat("cpu.stat", "nr_throttled") - before[1] }
  end

  def stress_pids
    limit = Integer(File.read("#{CGROUP}/pids.max").strip)
    before = cgroup_stat("pids.events", "max")
    # A shell gives up at once when fork fails, where Ruby keeps retrying.
    log = "/tmp/.pids"
    script = 'i=0; while [ "$i" -lt "$1" ]; do sleep 30 & i=$((i+1)); echo "$i"; done; echo done'
    pid = Process.spawn("/bin/sh", "-c", script, "sh", (limit + 16).to_s, out: log, err: File::NULL, pgroup: true)
    _, status = Timeout.timeout(30) { Process.wait2(pid) }
    lines = File.readlines(log, chomp: true)
    { "outcome" => status.success? || lines.include?("done") ? "not_limited" : "limited",
      "spawned" => lines.map(&:to_i).max.to_i, "events" => cgroup_stat("pids.events", "max") - before }
  ensure
    begin
      Process.kill("KILL", -pid) if pid
    rescue Errno::ESRCH
      nil
    end
    File.delete(log) if log && File.exist?(log)
  end

  def stress_storage
    path = "/workspace/.fill"
    chunk = "x" * (1024 * 1024)
    written = 0
    outcome = "not_limited"
    begin
      File.open(path, "wb") do |file|
        file.sync = true
        300.times do
          file.write(chunk)
          written += 1
        end
      end
    rescue Errno::ENOSPC
      outcome = "limited"
    ensure
      File.delete(path) if File.exist?(path)
    end
    { "outcome" => outcome, "written_mib" => written }
  end

  def stress_memory
    held = []
    80.times { held << Random.bytes(32 * 1024 * 1024) }
    { "outcome" => "not_limited" }
  end
end

WorkerProbe.main(ARGV) if $PROGRAM_NAME == __FILE__

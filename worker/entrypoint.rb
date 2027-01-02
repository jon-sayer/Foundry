require "uri"
require_relative "common"

# Runs one fixed task in a child process and enforces its deadline.
# See docs/worker.md for the tasks and exit codes.
module WorkerEntrypoint
  DEFAULT_DEADLINE = 60
  MAX_DEADLINE = 300
  GRACE = 2

  EXIT_OK = 0
  EXIT_ERROR = 1
  EXIT_FAILED = 3
  EXIT_USAGE = 64
  EXIT_TIMEOUT = 124
  EXIT_INT = 130
  EXIT_TERM = 143

  TASKS = %w[self-check endpoint workspace fail hold hang].freeze

  class UsageError < StandardError; end
  class TaskError < StandardError; end

  module_function

  # Accepts "[--deadline SECONDS] TASK [SECONDS]". Only `hold` takes an argument.
  def parse(argv)
    args = argv.dup
    deadline = DEFAULT_DEADLINE
    if args.first == "--deadline"
      args.shift
      deadline = seconds(args.shift, "--deadline")
    end
    task = args.shift || "self-check"
    raise UsageError, "unknown task; expected one of: #{TASKS.join(', ')}" unless TASKS.include?(task)

    duration = seconds(args.shift, "hold") if task == "hold" && !args.empty?
    raise UsageError, "unexpected arguments for #{task}" unless args.empty?

    { task: task, deadline: deadline, duration: duration }
  end

  def seconds(value, name)
    unless value.to_s.match?(/\A[1-9]\d{0,2}\z/) && value.to_i <= MAX_DEADLINE
      raise UsageError, "#{name} must be a whole number of seconds from 1 to #{MAX_DEADLINE}"
    end

    value.to_i
  end

  def main(argv, env = ENV, workspace = "/workspace")
    options = parse(argv)
    supervise(options, env, workspace)
  rescue UsageError => e
    WorkerCommon.emit("usage_error", message: e.message)
    EXIT_USAGE
  end

  def supervise(options, env, workspace)
    received = nil
    trap("TERM") { received ||= "TERM" }
    trap("INT") { received ||= "INT" }

    started = WorkerCommon.now
    pid = fork do
      Process.setpgid(0, 0)
      trap("TERM", "DEFAULT")
      trap("INT", "DEFAULT")
      exit!(run_task(options, env, workspace))
    end
    begin
      Process.setpgid(pid, pid)
    rescue Errno::EACCES, Errno::ESRCH
      # The child already moved on.
    end
    WorkerCommon.emit("started", task: options[:task], deadline: options[:deadline])

    loop do
      _, status = Process.wait2(pid, Process::WNOHANG)
      if status
        signal_group("KILL", pid)
        code = status.exitstatus || EXIT_ERROR
        WorkerCommon.emit("finished", task: options[:task], exit_code: code)
        return code
      end

      if received
        stop(pid)
        code = received == "TERM" ? EXIT_TERM : EXIT_INT
        WorkerCommon.emit("terminated", task: options[:task], signal: received, exit_code: code)
        return code
      end

      if WorkerCommon.now - started >= options[:deadline]
        stop(pid)
        WorkerCommon.emit("timed_out", task: options[:task], exit_code: EXIT_TIMEOUT)
        return EXIT_TIMEOUT
      end

      sleep 0.05
    end
  end

  def stop(pid)
    signal_group("TERM", pid)
    limit = WorkerCommon.now + GRACE
    reaped = false
    until reaped || WorkerCommon.now >= limit
      reaped = !Process.wait(pid, Process::WNOHANG).nil?
      sleep 0.05 unless reaped
    end
    WorkerCommon.emit("killed", reason: "ignored TERM for #{GRACE}s") unless reaped
    signal_group("KILL", pid)
    Process.wait(pid) unless reaped
  end

  def signal_group(signal, pid)
    Process.kill(signal, -pid)
  rescue Errno::ESRCH, Errno::EPERM
    nil
  end

  def run_task(options, env, workspace)
    case options[:task]
    when "self-check" then self_check(workspace)
    when "endpoint" then endpoint(env["WORKER_ENDPOINT"], env["WORKER_EXPECT_NONCE"])
    when "workspace" then workspace_check(workspace)
    when "fail"
      WorkerCommon.emit("failed", reason: "deliberate failure")
      return EXIT_FAILED
    when "hold"
      options[:duration] ? sleep(options[:duration]) : sleep
    when "hang"
      trap("TERM", "IGNORE")
      trap("INT", "IGNORE")
      WorkerCommon.emit("hanging")
      sleep
    end
    EXIT_OK
  rescue TaskError => e
    WorkerCommon.emit("error", message: e.message)
    EXIT_ERROR
  rescue StandardError => e
    WorkerCommon.emit("error", message: e.class.name)
    EXIT_ERROR
  end

  def self_check(workspace)
    status = WorkerCommon.status
    mounts = WorkerCommon.mounts.to_h { |mount| [ mount["path"], mount ] }
    checks = {
      "non_root" => Process.uid != 0 && Process.euid != 0,
      "no_capabilities" => WorkerCommon::CAPABILITY_SETS.all? { |set| status[set].to_s.match?(/\A0+\z/) },
      "no_new_privileges" => status["NoNewPrivs"] == "1",
      "read_only_root" => mounts.fetch("/", {}).fetch("options", []).include?("ro"),
      "workspace_tmpfs" => mounts.fetch(workspace, {})["type"] == "tmpfs"
    }
    WorkerCommon.emit("self_check", checks: checks)
    raise TaskError, "self-check failed" unless checks.values.all?

    workspace_check(workspace)
  end

  # Leaves a marker behind on purpose. A fresh container must never find one.
  def workspace_check(workspace)
    raise TaskError, "workspace is not empty" unless Dir.empty?(workspace)

    marker = File.join(workspace, "marker")
    File.write(marker, "foundry")
    raise TaskError, "workspace read-back failed" unless File.read(marker) == "foundry"

    WorkerCommon.emit("workspace_ok", path: workspace)
  end

  def endpoint(url, expected_nonce)
    uri = URI.parse(url.to_s)
    raise TaskError, "WORKER_ENDPOINT must be an http URL" unless uri.is_a?(URI::HTTP) && uri.scheme == "http" && uri.host

    code, body = WorkerCommon.http_get(uri.host, uri.port)
    raise TaskError, "endpoint returned status #{code}" unless code == 200

    payload = JSON.parse(body)
    raise TaskError, "unexpected endpoint identity" unless payload.is_a?(Hash) && payload["service"] == WorkerCommon::STUB_SERVICE
    raise TaskError, "endpoint nonce mismatch" if expected_nonce && payload["nonce"] != expected_nonce

    WorkerCommon.emit("endpoint_ok", host: uri.host, port: uri.port)
  rescue SocketError, SystemCallError, IOError, Timeout::Error, JSON::ParserError, URI::InvalidURIError => e
    raise TaskError, "endpoint unreachable or invalid (#{e.class})"
  end
end

exit(WorkerEntrypoint.main(ARGV)) if $PROGRAM_NAME == __FILE__

require "json"
require "socket"
require "timeout"

# Helpers shared by the worker entrypoint, the probe and the stub endpoint.
module WorkerCommon
  STUB_SERVICE = "foundry-worker-stub".freeze
  CAPABILITY_SETS = %w[CapInh CapPrm CapEff CapBnd CapAmb].freeze

  module_function

  def now
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  def emit(event, **fields)
    $stdout.puts(JSON.generate({ event: event }.merge(fields)))
    $stdout.flush
  end

  def status(pid = "self")
    File.readlines("/proc/#{pid}/status", chomp: true).to_h do |line|
      key, value = line.split(":", 2)
      [ key, value.to_s.strip ]
    end
  end

  # One entry per mount: mount point, per-mount options, filesystem type and super options.
  def mounts(text = File.read("/proc/self/mountinfo"))
    text.each_line.map do |line|
      left, right = line.split(" - ", 2)
      fields = left.split
      type, _source, super_options = right.split
      { "path" => fields[4], "options" => fields[5].split(","), "type" => type,
        "super_options" => super_options.to_s.split(",") }
    end
  end

  # Returns "connected", or the reason the connection failed.
  def tcp_connect(host, port, timeout: 3)
    socket = Socket.tcp(host, port, connect_timeout: timeout)
    socket.close
    "connected"
  rescue Errno::ETIMEDOUT
    "timeout"
  rescue Errno::ECONNREFUSED
    "refused"
  rescue Errno::ENETUNREACH, Errno::EHOSTUNREACH
    "unreachable"
  rescue SocketError
    "unresolved"
  rescue SystemCallError, IOError => e
    "error:#{e.class}"
  end

  # Minimal HTTP GET, so no proxy settings or redirects can change where it goes.
  def http_get(host, port, path = "/", timeout: 5)
    Timeout.timeout(timeout) do
      Socket.tcp(host, port, connect_timeout: timeout) do |socket|
        socket.write("GET #{path} HTTP/1.0\r\nHost: #{host}\r\nConnection: close\r\n\r\n")
        response = socket.read(65_536).to_s
        head, body = response.split("\r\n\r\n", 2)
        [ head.to_s[/\AHTTP\/1\.[01] (\d{3})/, 1].to_i, body.to_s ]
      end
    end
  end
end

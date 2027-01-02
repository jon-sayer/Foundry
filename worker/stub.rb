require "securerandom"
require_relative "common"

# Controlled test endpoint for FND-007. It answers every request with a fixed identity and
# a nonce, and stands in for the worker API that FND-008 will provide.
module WorkerStub
  module_function

  def response(nonce)
    body = JSON.generate(service: WorkerCommon::STUB_SERVICE, nonce: nonce)
    "HTTP/1.0 200 OK\r\nContent-Type: application/json\r\nContent-Length: #{body.bytesize}\r\n\r\n#{body}"
  end

  def serve(server, nonce)
    loop do
      client = server.accept
      begin
        client.readpartial(4096) if client.wait_readable(2)
        client.write(response(nonce))
      rescue IOError, SystemCallError
        # A probe that only opens a connection is expected.
      ensure
        client.close
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  trap("TERM") { exit!(0) }
  trap("INT") { exit!(0) }
  port = Integer(ENV.fetch("STUB_PORT", "8080"))
  nonce = ENV["STUB_NONCE"].to_s
  nonce = SecureRandom.hex(8) if nonce.empty?
  server = TCPServer.new("0.0.0.0", port)
  WorkerCommon.emit("stub_ready", port: port)
  WorkerStub.serve(server, nonce)
end

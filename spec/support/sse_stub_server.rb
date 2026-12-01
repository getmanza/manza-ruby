# frozen_string_literal: true

require "socket"
require "timeout"

# A local HTTP server for the listen stream specs. VCR cannot record a
# server-sent event stream, and WebMock hands Net::HTTP a buffered body, so
# these specs talk to a real socket. Each connection runs the next script, a
# lambda that writes the response to the socket; the connection closes when
# the script returns (a dropped stream). Requests are recorded as header Hashes
# (lowercase names) with :path.
class SseStubServer
  STREAM_HEADER = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n"

  attr_reader :requests

  # A script that opens an event stream and writes each part, flushing
  # between them, then drops the connection.
  def self.stream(*parts)
    lambda do |socket|
      socket.write(STREAM_HEADER)
      parts.each do |part|
        socket.write(part)
        socket.flush
      end
    end
  end

  # A script that answers with a status and a JSON error body.
  def self.status(code, body: nil, headers: {})
    lambda do |socket|
      payload = body.nil? ? "" : JSON.generate(body)
      lines = ["HTTP/1.1 #{code} Status", "Content-Type: application/json", "Content-Length: #{payload.bytesize}",
               "Connection: close"]
      headers.each { |name, value| lines << "#{name}: #{value}" }
      socket.write("#{lines.join("\r\n")}\r\n\r\n#{payload}")
    end
  end

  def self.frame(event:, data:, id: nil)
    lines = []
    lines << "id: #{id}" if id
    lines << "event: #{event}"
    lines << "data: #{data.is_a?(String) ? data : JSON.generate(data)}"
    "#{lines.join("\n")}\n\n"
  end

  def initialize(*scripts)
    @server = TCPServer.new("127.0.0.1", 0)
    @scripts = scripts
    @requests = []
    @thread = Thread.new { serve }
  end

  def port
    @server.addr[1]
  end

  def base_url
    "http://127.0.0.1:#{port}"
  end

  def stop
    @thread.kill
    @server.close
  end

  private

  def serve
    @scripts.each do |script|
      socket = @server.accept
      @requests << read_request(socket)
      script.call(socket)
    rescue IOError, SystemCallError
      nil
    ensure
      socket&.close
    end
  end

  def read_request(socket)
    _method, path, = socket.gets.to_s.split
    headers = { path: path }
    while (line = socket.gets) && line != "\r\n"
      name, value = line.split(":", 2)
      headers[name.strip.downcase] = value.to_s.strip
    end
    headers
  end
end

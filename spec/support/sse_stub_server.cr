require "http/headers"
require "socket"

# A local HTTP server for the listen stream specs: there is no cassette for
# a server-sent event stream, and `HTTP::Server` cannot drop a connection
# mid-frame, so these specs talk to a raw socket. Each connection runs the
# next script, a proc that writes the response to the socket; the
# connection closes when the script returns (a dropped stream). Requests are
# recorded with their path (and query) and headers.
class SseStubServer
  STREAM_HEADER = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n"

  alias Script = Proc(TCPSocket, Nil)

  record Request, path : String, headers : HTTP::Headers

  getter requests = [] of Request
  @sockets = [] of TCPSocket

  # A script that opens an event stream and writes each part, flushing
  # between them, then drops the connection.
  def self.stream(*parts : String) : Script
    list = parts.to_a
    ->(socket : TCPSocket) do
      socket << STREAM_HEADER
      list.each do |part|
        socket << part
        socket.flush
      end
      nil
    end
  end

  # A script that answers with a status and a body (JSON by default).
  def self.status(code : Int32, body : String = "", headers : Hash(String, String) = {} of String => String) : Script
    ->(socket : TCPSocket) do
      lines = ["HTTP/1.1 #{code} Status", "Content-Type: application/json", "Content-Length: #{body.bytesize}", "Connection: close"]
      headers.each { |name, value| lines << "#{name}: #{value}" }
      socket << lines.join("\r\n") << "\r\n\r\n" << body
      socket.flush
      nil
    end
  end

  # One SSE frame. `data` is written as given (a JSON text, or anything
  # else for a malformed frame).
  def self.frame(event : String, data : String, id : String? = nil) : String
    lines = [] of String
    lines << "id: #{id}" if id
    lines << "event: #{event}"
    lines << "data: #{data}"
    "#{lines.join("\n")}\n\n"
  end

  def initialize(scripts : Array(Script))
    @server = TCPServer.new("127.0.0.1", 0)
    @port = @server.local_address.port
    spawn { serve(scripts) }
  end

  def url : String
    "http://127.0.0.1:#{@port}"
  end

  # Stops listening and drops every open connection, so a stream still
  # reading (a spec that timed out) gets an error instead of hanging on.
  def close
    @server.close unless @server.closed?
    @sockets.each { |socket| socket.close unless socket.closed? }
  end

  private def serve(scripts : Array(Script))
    scripts.each do |script|
      socket = @server.accept? || return
      @sockets << socket
      begin
        @requests << read_request(socket)
        script.call(socket)
      rescue IO::Error
      ensure
        socket.close
      end
    end
  end

  private def read_request(socket : TCPSocket) : Request
    _method, path = socket.gets.to_s.split(' ', 3)
    headers = HTTP::Headers.new
    while (line = socket.gets) && !line.empty?
      name, value = line.split(':', 2)
      headers[name.strip] = value.strip
    end
    Request.new(path, headers)
  end
end

# Runs the block in its own fiber and fails it after `span`: `crystal spec`
# has no timeout, and a stream that never ends would hang the suite. Crystal
# cannot cancel a fiber, so a timed-out block is stopped by its own bounds:
# `with_sse_server` closes the server's connections, and the stream specs'
# sleeper raises after MAX_RECONNECTS. A fiber left behind does not keep the
# process alive (it exits with the main fiber).
def within(span : Time::Span, &block : ->)
  done = Channel(Exception?).new(1)
  spawn do
    block.call
    done.send(nil)
  rescue ex
    done.send(ex)
  end

  select
  when failure = done.receive
    raise failure if failure
  when timeout(span)
    raise "timed out after #{span}"
  end
end

# Serves the scripts, one per connection, and yields the server, failing
# after 10 seconds.
def with_sse_server(*scripts : SseStubServer::Script, &block : SseStubServer ->)
  server = SseStubServer.new(scripts.to_a)
  begin
    within(10.seconds) { block.call(server) }
  ensure
    server.close
  end
end

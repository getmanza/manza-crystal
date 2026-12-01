require "../spec_helper"

# The listen stream against a real local socket (spec/support/sse_stub_server.cr):
# there is no cassette for server-sent events. Only create and close replay
# cassettes (resources_spec.cr). Mirrors manza-ruby's
# spec/manza/webhook_listener_stream_spec.rb.
private TOKEN_PATH     = "/api/webhook_listeners/stream/signed-token"
private BODY_JSON      = %({"event":"payment_link.paid","event_id":"evt_1","data":{"id":"pl_1"}})
private CLOSED_DATA    = %({"id":"whl_1","reason":"closed"})
private MAX_RECONNECTS = 20

private def closed_frame : String
  SseStubServer.frame(event: "listener_closed", data: CLOSED_DATA)
end

private def webhook_data(id = "dlv_1", event_type = "payment_link.paid", event_id = "evt_1", body : String? = BODY_JSON) : String
  data = {"id" => id, "event_type" => event_type, "event_id" => event_id} of String => String
  data["body"] = body if body
  data.to_json
end

private def webhook_frame(stream_id : String, id = "dlv_1") : String
  SseStubServer.frame(event: "webhook", id: stream_id, data: webhook_data(id: id))
end

private def client_for(server : SseStubServer, api_version : String? = nil) : Manza::Client
  Manza::Client.new(api_key: "sk_test_stream", base_url: server.url, api_version: api_version)
end

# A stream whose backoff sleeps are recorded instead of slept.
private def stream_for(server : SseStubServer, url = TOKEN_PATH, last_event_id : String? = nil,
                       waits = [] of Time::Span) : Manza::WebhookListenerStream
  sleeper = ->(span : Time::Span) do
    # A stream that never ends must not reconnect forever (see `within`).
    raise "more than #{MAX_RECONNECTS} reconnects" if waits.size >= MAX_RECONNECTS
    waits << span
    Fiber.yield
  end
  Manza::WebhookListenerStream.new(client_for(server), url, last_event_id: last_event_id, sleeper: sleeper)
end

private def collect(stream : Manza::WebhookListenerStream) : Array(Manza::ListenerEvent | Manza::ListenerClosed)
  items = [] of Manza::ListenerEvent | Manza::ListenerClosed
  stream.each { |item| items << item }
  items
end

describe Manza::WebhookListenerStream do
  it "yields webhook frames with the raw body, skipping heartbeats and other events" do
    with_sse_server(SseStubServer.stream(
      ": heartbeat\n\n",
      SseStubServer.frame(event: "pgbus:connected", data: %({"queue":"whl_x"})),
      webhook_frame("41"),
      closed_frame
    )) do |server|
      items = collect(stream_for(server))

      items.should eq([
        Manza::ListenerEvent.new("dlv_1", "payment_link.paid", "evt_1", BODY_JSON, "41"),
        Manza::ListenerClosed.new("whl_1", "closed"),
      ])
    end
  end

  it "sends the API key and asks for an event stream, with no Last-Event-ID on a fresh start" do
    with_sse_server(SseStubServer.stream(closed_frame)) do |server|
      Manza::WebhookListenerStream.new(client_for(server, api_version: "2026-11-13"), TOKEN_PATH).each { }

      request = server.requests.first
      request.path.should eq(TOKEN_PATH)
      request.headers["Authorization"]?.should eq("Bearer sk_test_stream")
      request.headers["Accept"]?.should eq("text/event-stream")
      request.headers["Accept-Encoding"]?.should eq("identity")
      request.headers["Cache-Control"]?.should eq("no-cache")
      request.headers["Manza-Version"]?.should eq("2026-11-13")
      request.headers["User-Agent"]?.should eq("manza-crystal/#{Manza::VERSION}")
      request.headers.has_key?("Last-Event-ID").should be_false
    end
  end

  it "resumes after a given last_event_id" do
    with_sse_server(SseStubServer.stream(closed_frame)) do |server|
      stream_for(server, last_event_id: "17").each { }

      server.requests.first.headers["Last-Event-ID"]?.should eq("17")
    end
  end

  it "yields each frame as it arrives, before the connection ends, even when split across writes" do
    gate = Channel(Nil).new(1)
    frame = webhook_frame("1")
    script = ->(socket : TCPSocket) do
      socket << SseStubServer::STREAM_HEADER
      socket << frame[0, 20]
      socket.flush
      sleep 50.milliseconds
      socket << frame[20..]
      socket.flush
      gate.receive
      socket << closed_frame
      socket.flush
      nil
    end

    with_sse_server(script) do |server|
      seen = [] of String
      stream_for(server).each do |item|
        seen << item.class.name
        gate.send(nil) if item.is_a?(Manza::ListenerEvent)
      end

      seen.should eq(["Manza::ListenerEvent", "Manza::ListenerClosed"])
    end
  end

  it "returns the listener_closed frame at once, without waiting for the server to hang up, and does not reconnect" do
    hold = Channel(Nil).new
    script = ->(socket : TCPSocket) do
      socket << SseStubServer::STREAM_HEADER << closed_frame
      socket.flush
      hold.receive? # keeps the connection open until the spec is done
      nil
    end

    with_sse_server(script) do |server|
      result = stream_for(server).each { }

      result.should eq(Manza::ListenerClosed.new("whl_1", "closed"))
      server.requests.size.should eq(1)
    end
    hold.close
  end

  it "reconnects after a drop with the last complete frame's id, re-delivering a frame cut off mid-way" do
    with_sse_server(
      SseStubServer.stream(webhook_frame("1"), "id: 2\nevent: webhook\ndata: {\"id\":"),
      SseStubServer.stream(webhook_frame("2", id: "dlv_2"), closed_frame)
    ) do |server|
      waits = [] of Time::Span
      items = collect(stream_for(server, waits: waits))

      items.compact_map { |item| item.stream_id if item.is_a?(Manza::ListenerEvent) }.should eq(["1", "2"])
      server.requests.map(&.headers["Last-Event-ID"]?).should eq([nil, "1"])
      # The first connection delivered a webhook, so the backoff stays at its start.
      waits.should eq([0.5.seconds])
    end
  end

  # A header cannot carry it, so resuming with it would fail on every
  # reconnect: the frame keeps the last good id instead.
  it "ignores a frame id holding a control character, resuming after the last good one" do
    bad_id = "id: 4\rX\nevent: webhook\ndata: #{webhook_data(id: "dlv_4")}\n\n"
    with_sse_server(
      SseStubServer.stream(webhook_frame("1"), bad_id),
      SseStubServer.stream(closed_frame)
    ) do |server|
      items = collect(stream_for(server))

      items.compact_map { |item| item.stream_id if item.is_a?(Manza::ListenerEvent) }.should eq(["1", "1"])
      server.requests.map(&.headers["Last-Event-ID"]?).should eq([nil, "1"])
    end
  end

  it "backs off, doubling, through drops, a 429's Retry-After and a 5xx once the stream has opened" do
    with_sse_server(
      SseStubServer.stream(": heartbeat\n\n"),
      SseStubServer.stream(": heartbeat\n\n"),
      SseStubServer.status(429, %({"error":{"type":"rate_limit_error","message":"Slow down"}}), {"Retry-After" => "3"}),
      SseStubServer.status(503, %({"error":{"message":"Unavailable"}})),
      SseStubServer.stream(closed_frame)
    ) do |server|
      waits = [] of Time::Span
      stream_for(server, waits: waits).each { }

      # A connection that drops at once, with no webhook, does not reset it.
      waits.should eq([0.5.seconds, 1.second, 3.seconds, 4.seconds])
      server.requests.size.should eq(5)
    end
  end

  it "raises the mapped error when the first connect is refused, without retrying" do
    with_sse_server(SseStubServer.status(403, %({"error":{"type":"forbidden_error","message":"Stream refused"}}))) do |server|
      error = expect_raises(Manza::Error) { stream_for(server).each { } }
      error.status.should eq(403)
      error.kind.should eq("forbidden")
      error.message.should eq("Stream refused")
      server.requests.size.should eq(1)
    end
  end

  it "raises EntityRestrictedError when the entity is read-only" do
    with_sse_server(SseStubServer.status(403, %({"error":{"type":"entity_restricted","message":"Entity is restricted"}}))) do |server|
      expect_raises(Manza::EntityRestrictedError) { stream_for(server).each { } }
    end
  end

  it "raises the mapped error when a reconnect is refused" do
    with_sse_server(
      SseStubServer.stream(webhook_frame("1")),
      SseStubServer.status(404, %({"error":{"type":"not_found_error","message":"Not found"}}))
    ) do |server|
      error = expect_raises(Manza::Error) { stream_for(server).each { } }
      error.kind.should eq("not_found")
    end
  end

  it "starts afresh on a second call: a failed first connect raises again, never taken for a drop" do
    with_sse_server(SseStubServer.stream(webhook_frame("1")), SseStubServer.stream(closed_frame)) do |server|
      stream = stream_for(server)
      stream.each { }
      server.close

      expect_raises(Manza::ConnectionError) { stream.each { } }
    end
  end

  it "retries a reconnect answered with something that is not HTTP" do
    garbage = ->(socket : TCPSocket) { socket << "garbage\r\n\r\n"; socket.flush; nil }
    with_sse_server(SseStubServer.stream(webhook_frame("1")), garbage, SseStubServer.stream(closed_frame)) do |server|
      waits = [] of Time::Span
      result = stream_for(server, waits: waits).each { }

      result.should eq(Manza::ListenerClosed.new("whl_1", "closed"))
      server.requests.size.should eq(3)
    end
  end

  it "raises ConnectionError when the first connect is answered with something that is not HTTP" do
    garbage = ->(socket : TCPSocket) { socket << "garbage\r\n\r\n"; socket.flush; nil }
    with_sse_server(garbage) do |server|
      expect_raises(Manza::ConnectionError) { stream_for(server).each { } }
      server.requests.size.should eq(1)
    end
  end

  it "raises ConnectionError when the first connect fails" do
    closed = TCPServer.new("127.0.0.1", 0)
    port = closed.local_address.port
    closed.close
    client = Manza::Client.new(api_key: "sk_test_stream", base_url: "http://127.0.0.1:#{port}")

    within(10.seconds) do
      expect_raises(Manza::ConnectionError) { Manza::WebhookListenerStream.new(client, TOKEN_PATH).each { } }
    end
  end

  # HTTP::Client retries a request once by itself on a reused connection;
  # the stream must never re-send on its own, or a drop re-sends the GET
  # without Last-Event-ID and repeats frames. (Stdlibs before the current
  # one also re-send once on a fresh connection; CI runs the latest.)
  it "never lets HTTP::Client re-send the request on its own" do
    hang_up = ->(_socket : TCPSocket) { nil }
    with_sse_server(hang_up, hang_up) do |server|
      expect_raises(Manza::ConnectionError) { stream_for(server).each { } }
      server.requests.size.should eq(1)
    end
  end

  it "refuses a 2xx that is not an event stream, without retrying" do
    with_sse_server(SseStubServer.status(200, %({"ok":true}))) do |server|
      error = expect_raises(Manza::Error, %r{not text/event-stream}) { stream_for(server).each { } }
      error.status.should eq(200)
      error.kind.should eq("api")
      server.requests.size.should eq(1)
    end
  end

  it "never follows a redirect" do
    with_sse_server(SseStubServer.status(302, "", {"Location" => "https://elsewhere.example/stream"})) do |server|
      error = expect_raises(Manza::Error) { stream_for(server).each { } }
      error.status.should eq(302)
      server.requests.size.should eq(1)
    end
  end

  it "raises on a webhook frame without a body" do
    with_sse_server(SseStubServer.stream(SseStubServer.frame(event: "webhook", id: "9", data: webhook_data(body: nil)))) do |server|
      expect_raises(Manza::Error, /malformed webhook frame "9"/) { stream_for(server).each { } }
    end
  end

  it "raises on a webhook frame with an empty body" do
    with_sse_server(SseStubServer.stream(SseStubServer.frame(event: "webhook", id: "9", data: webhook_data(body: "")))) do |server|
      expect_raises(Manza::Error, /malformed webhook frame "9"/) { stream_for(server).each { } }
    end
  end

  it "raises on a listener_closed frame whose data is not JSON" do
    with_sse_server(SseStubServer.stream(SseStubServer.frame(event: "listener_closed", data: "not json"))) do |server|
      expect_raises(Manza::Error, /malformed frame/) { stream_for(server).each { } }
    end
  end

  it "accepts an absolute stream_url on the API host" do
    with_sse_server(SseStubServer.stream(closed_frame)) do |server|
      stream_for(server, url: "#{server.url}#{TOKEN_PATH}").each { }

      server.requests.first.path.should eq(TOKEN_PATH)
    end
  end

  # The create cassette's stream_url is on staging.zazu.ma while the client
  # talks to ma.manza.dev: the key goes only to the API host.
  it "reads an absolute stream_url on another host on the API host, never sending the key to its host" do
    with_sse_server(SseStubServer.stream(closed_frame)) do |server|
      stream_for(server, url: "https://elsewhere.example#{TOKEN_PATH}?resume=1").each { }

      server.requests.size.should eq(1)
      server.requests.first.path.should eq("#{TOKEN_PATH}?resume=1")
      server.requests.first.headers["Authorization"]?.should eq("Bearer sk_test_stream")
    end
  end

  it "reads a protocol-relative stream_url on the API host too" do
    with_sse_server(SseStubServer.stream(closed_frame)) do |server|
      stream_for(server, url: "//elsewhere.example#{TOKEN_PATH}").each { }

      server.requests.first.path.should eq(TOKEN_PATH)
    end
  end

  it "refuses a blank stream_url, one without a path, or one with whitespace, control or non-ASCII characters, before connecting" do
    with_sse_server(SseStubServer.stream(closed_frame)) do |server|
      ["", "https://elsewhere.example", "https://elsewhere.example?token=1", "?token=1",
       "/api/webhook_listeners/stream/a b", "/api/webhook_listeners/stream/a\r\nX-Injected: 1",
       "/api/webhook_listeners/stream/tök"].each do |url|
        expect_raises(Manza::ArgumentError) { stream_for(server, url: url).each { } }
      end
      server.requests.should be_empty
    end
  end

  it "lets an exception from the block propagate as it is, without reconnecting" do
    with_sse_server(SseStubServer.stream(webhook_frame("1")), SseStubServer.stream(closed_frame)) do |server|
      # An IO::Error, the same class as a dropped connection.
      expect_raises(IO::Error, "local forward failed") do
        stream_for(server).each { raise IO::Error.new("local forward failed") }
      end
      server.requests.size.should eq(1)
    end
  end
end

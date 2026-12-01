module Manza
  # One `webhook` frame of a listen session's stream (beta). `id` is the
  # delivery id, `body` the exact JSON text to forward (never re-serialize
  # it: a signature covers these bytes), and `stream_id` the frame's SSE id,
  # which `last_event_id` resumes after.
  record ListenerEvent, id : String, event_type : String, event_id : String, body : String, stream_id : String?

  # The `listener_closed` frame that ends a listen session's stream (beta).
  # `reason` is an open string: `closed`, `revoked` or `key_changed` today.
  record ListenerClosed, id : String?, reason : String?

  # Reads a listen session's server-sent event stream (beta). Built by
  # `Resources::WebhookListeners#stream`; see there for the contract.
  class WebhookListenerStream
    # Reconnect backoff: doubles from BACKOFF_INITIAL up to BACKOFF_MAX, and
    # resets after a connection delivered a webhook or stayed up for
    # BACKOFF_MAX.
    BACKOFF_INITIAL = 0.5.seconds
    BACKOFF_MAX     = 10.seconds
    # The server sends a heartbeat comment every 15 seconds: a connection
    # silent for this long is dead, and is reopened with Last-Event-ID.
    READ_TIMEOUT = 60.seconds

    alias Item = ListenerEvent | ListenerClosed

    # An exception the caller's block raised, carried past the transport
    # rescue so it is re-raised as it was, never taken for a dropped stream.
    private class CallerError < Exception
      getter original : Exception

      def initialize(@original : Exception)
        super(@original.message)
      end
    end

    # Parses server-sent events line by line for one connection. `last_id`
    # advances only once a frame is complete (its blank line), so a drop
    # mid-frame re-delivers it.
    private class FrameParser
      getter last_id : String?

      def initialize(@last_id : String?, @status : Int32)
        @event = nil.as(String?)
        @data = [] of String
        @id = nil.as(String?)
      end

      # Takes one line without its line break. Returns a ListenerEvent for a
      # webhook frame and a ListenerClosed for listener_closed when the line
      # completes a frame; nil otherwise (comments, i.e. heartbeats, and any
      # other event are skipped).
      def feed(line : String) : Item?
        return dispatch if line.empty?

        field(line)
        nil
      end

      private def field(line : String) : Nil
        return if line.starts_with?(':')

        name, _, value = line.partition(':')
        value = value.lchop(' ')
        case name
        when "event" then @event = value
        when "data"  then @data << value
          # An id a header cannot carry (NUL, CR, any control character) is
          # ignored: resuming with it would fail on every reconnect.
        when "id" then @id = value unless value.each_char.any?(&.control?)
        end
      end

      # A frame without its own id line carries the last one (the SSE
      # last-event-ID rule).
      private def dispatch : Item?
        stream_id = @id || @last_id
        item = case @event
               when "webhook"         then webhook_event(stream_id)
               when "listener_closed" then listener_closed
               end
        @last_id = stream_id
        @event = nil
        @data.clear
        @id = nil
        item
      end

      # A frame without a body would be forwarded as an empty POST.
      private def webhook_event(stream_id : String?) : ListenerEvent
        frame = parse_data
        id, event_type, event_id, body = {"id", "event_type", "event_id", "body"}.map { |key| frame[key]?.try(&.as_s?) }
        unless id && event_type && event_id && body && !id.empty? && !event_type.empty? && !event_id.empty? && !body.empty?
          raise malformed("malformed webhook frame #{stream_id.inspect}: missing id, event_type, event_id or body")
        end

        ListenerEvent.new(id, event_type, event_id, body, stream_id)
      end

      private def listener_closed : ListenerClosed
        frame = parse_data
        ListenerClosed.new(frame["id"]?.try(&.as_s?), frame["reason"]?.try(&.as_s?))
      end

      private def parse_data : Hash(String, JSON::Any)
        JSON.parse(@data.join('\n')).as_h? || raise malformed("malformed frame: data is not a JSON object")
      rescue ex : JSON::ParseException
        raise malformed("malformed frame: #{ex.message}")
      end

      private def malformed(message : String) : Error
        Error.new(message, @status, "api", nil, nil, nil, nil, JSON::Any.new(nil))
      end
    end

    # `sleeper` waits out the reconnect backoff (specs record it instead).
    def initialize(@client : Client, @stream_url : String, last_event_id : String? = nil,
                   @sleeper : Proc(Time::Span, Nil) = ->(span : Time::Span) { sleep(span) })
      @last_id = last_event_id
      @opened = false
      @delivered = false
      @connected_at = nil.as(Clock?)
    end

    # Yields ListenerEvent and ListenerClosed values until the stream ends;
    # returns the ListenerClosed.
    def each(& : Item ->) : ListenerClosed
      target = target_path
      backoff = BACKOFF_INITIAL
      # Each call starts afresh: only a connect of this call that opened
      # makes a later transport failure a dropped stream.
      @opened = false
      loop do
        wait = backoff
        @delivered = false
        @connected_at = nil
        begin
          closed = read_connection(target) { |item| yield item }
          return closed if closed

          # Only a healthy connection resets the backoff: one that opens and
          # drops at once is retried more slowly each time.
          connected_at = @connected_at
          if @delivered || (connected_at && now - connected_at >= BACKOFF_MAX)
            backoff = wait = BACKOFF_INITIAL
          end
        rescue ex : CallerError
          raise ex.original
        rescue ex : ConnectionError
          raise ex unless @opened
        rescue ex : Error
          raise ex unless @opened && ex.kind.in?("rate_limit", "server")

          if ex.kind == "rate_limit" && (seconds = ex.retry_after) && seconds > 0
            wait = {wait, seconds.seconds}.max
          end
        end

        @sleeper.call(wait)
        backoff = {backoff * 2, BACKOFF_MAX}.min
      end
    end

    # One connection. Returns the ListenerClosed that ended the stream, or
    # nil when the connection dropped. Raises `Manza::Error` for a refused
    # connect and `Manza::ConnectionError` when it never opened.
    private def read_connection(target : String, & : Item ->) : ListenerClosed?
      streaming = false
      parser = nil.as(FrameParser?)
      closed = nil.as(ListenerClosed?)
      @client.open_stream(target, @last_id, READ_TIMEOUT) do |response|
        raise_unless_stream!(response)
        streaming = true
        @opened = true
        @connected_at = now
        frames = FrameParser.new(@last_id, response.status_code)
        parser = frames
        io = response.body_io
        while line = io.gets(chomp: false)
          # A line cut off by the end of the stream is not a line.
          break unless line.ends_with?('\n')

          item = frames.feed(line.chomp)
          next unless item

          @delivered = true if item.is_a?(ListenerEvent)
          begin
            yield item
          rescue ex
            raise CallerError.new(ex)
          end
          if item.is_a?(ListenerClosed)
            closed = item
            break
          end
        end
      end
      closed
    rescue ex : CallerError | Error
      raise ex
    rescue ex
      # A transport failure: IO and TLS errors, and what `HTTP::Client`
      # raises for an answer that is not HTTP (a plain `Exception` or
      # `::ArgumentError` from its status-line and header parsing). The
      # caller's exceptions arrive wrapped in CallerError, never here.
      raise ConnectionError.new("Stream connection failed: #{ex.message}") unless streaming

      nil
    ensure
      if frames = parser
        @last_id = frames.last_id
      end
    end

    # A redirect is never followed (it could carry the key elsewhere): a 3xx
    # raises like any other refusal.
    private def raise_unless_stream!(response : HTTP::Client::Response) : Nil
      status = response.status_code
      unless (200..299).includes?(status)
        raw = response.body_io?.try(&.gets_to_end) || ""
        raise Error.from_response(status, response.headers, parse_json(raw))
      end

      content_type = response.headers["Content-Type"]?
      return if content_type.to_s.split(';').first.strip.downcase == "text/event-stream"

      # Not a ConnectionError: a misrouted answer is not retried.
      raise Error.new("Stream answered #{status} with Content-Type #{content_type.inspect}, not text/event-stream",
        status, "api", nil, nil, response.headers["X-Request-Id"]?, nil, JSON::Any.new(nil))
    end

    private def parse_json(raw : String) : JSON::Any
      return JSON::Any.new(nil) if raw.empty?

      JSON.parse(raw)
    rescue JSON::ParseException
      JSON::Any.new(raw)
    end

    # The stream_url's path and query, read on the client's base URL. An
    # absolute stream_url's own scheme and host are ignored, so the API key
    # never leaves the API host: staging answers with a legacy host
    # (staging.zazu.ma) while clients talk to ma.manza.dev, the same app.
    private def target_path : String
      raise Manza::ArgumentError.new("webhook listener has no stream_url") if @stream_url.strip.empty?

      uri = begin
        URI.parse(@stream_url)
      rescue URI::Error
        raise Manza::ArgumentError.new("webhook listener stream_url is not a URL")
      end
      path = uri.path.lstrip('/')
      raise Manza::ArgumentError.new("webhook listener stream_url has no path") if path.empty?
      if @stream_url.each_char.any? { |char| !char.ascii? || char.whitespace? || char.control? }
        raise Manza::ArgumentError.new("webhook listener stream_url holds whitespace, control or non-ASCII characters")
      end

      query = uri.query
      query && !query.empty? ? "/#{path}?#{query}" : "/#{path}"
    end

    # A monotonic clock reading: `Time.instant` where the compiler has it
    # (Crystal 1.19+, where `Time.monotonic` is deprecated).
    {% if Time.class.has_method?(:instant) %}
      private alias Clock = Time::Instant

      private def now : Clock
        Time.instant
      end
    {% else %}
      private alias Clock = Time::Span

      private def now : Clock
        Time.monotonic
      end
    {% end %}
  end
end

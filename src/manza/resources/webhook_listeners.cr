module Manza
  module Resources
    # Listen sessions (beta): a copy of the entity's webhook events (and,
    # with `authorizer: true`, its transfer-authorization challenges)
    # streamed to a local tool over server-sent events, with no public
    # endpoint. The server sends bodies unsigned: sign each one when you
    # forward it, with the session's `signing_secret` (`Manza::Webhook.sign`).
    #
    # ```
    # listener = manza.webhook_listeners.create(events: ["payment_link.paid"])
    # # `stream` blocks until the session ends: close it from elsewhere (a
    # # signal handler, another fiber); the stream then ends on listener_closed.
    # Signal::INT.trap { manza.webhook_listeners.close(listener.body["id"].as_s) }
    # begin
    #   manza.webhook_listeners.stream(listener) do |event|
    #     next unless event.is_a?(Manza::ListenerEvent)
    #     # POST event.body to the local server, signed with listener.body["signing_secret"]
    #   end
    # ensure
    #   # A stream that raised leaves the session open (one of 10 slots, 12 hours).
    #   begin
    #     manza.webhook_listeners.close(listener.body["id"].as_s)
    #   rescue ex : Manza::Error | Manza::ConnectionError
    #     # not_found: already closed; report anything else, keeping the stream's exception
    #     STDERR.puts ex.message unless ex.is_a?(Manza::Error) && ex.kind == "not_found"
    #   end
    # end
    # ```
    #
    # Needs the `webhook_listeners:write` scope. Beta: the API may change
    # this surface in a minor release.
    class WebhookListeners < Base
      # The API key scope every listen call needs.
      SCOPE = "webhook_listeners:write"

      # POST /api/webhook_listeners
      #
      # `events`: event names to receive; empty (the default) means every
      # subscribable event. `authorizer: true` also mirrors each
      # `payment.authorization_requested` challenge and needs
      # `transfers:authorize` on the same key.
      #
      # 201 `{id, events, authorizer, expires_at, stream_url, signing_secret}`.
      # The session lasts 12 hours; `signing_secret` is the key's listen
      # secret, the same on every session of that key. An unknown event or a
      # tenth open session raises `Manza::Error` (`kind` "validation",
      # `param` "events"), more than 10 creates a minute `kind`
      # "rate_limit", and a missing scope `kind` "forbidden" (`type`
      # "insufficient_scope").
      def create(events : Array(String) = [] of String, authorizer : Bool = false) : Response
        http_post("api/webhook_listeners", body: {events: events, authorizer: authorizer}.to_json)
      end

      # DELETE /api/webhook_listeners/:id
      #
      # Closes the session (204); an open stream gets a final
      # `listener_closed` frame. Another key's session raises `Manza::Error`
      # (`kind` "not_found").
      def close(id : String) : Response
        http_delete(encode_path("api/webhook_listeners", id))
      end

      # GET {stream_url}: reads the session's server-sent event stream and
      # yields a `Manza::ListenerEvent` per webhook (its `body` the exact
      # JSON text to forward), then a `Manza::ListenerClosed` when the
      # session is closed, revoked or its key changed, which ends the stream
      # and is returned.
      #
      # `listener`: the create `Response`, its body, or its `stream_url`.
      # `last_event_id`: resume after a `Manza::ListenerEvent#stream_id`
      # seen earlier (the server keeps about 5 minutes of frames).
      #
      # A dropped connection is reopened with `Last-Event-ID`, backing off
      # from 0.5s to 10s (at least a 429's `Retry-After`), so no frame the
      # server still keeps is lost or repeated. Raises, ending the stream:
      # - `Manza::Error` for a refused connect, with the `kind` of its
      #   status: "forbidden" for a 403 (how the API refuses a connect, a
      #   reconnect to an expired or closed session included: create a new
      #   one; `Manza::EntityRestrictedError` while the entity is
      #   read-only), "not_found" for a 404, "authentication" for a 401, and
      #   on the first connect also "rate_limit" (429) or "server" (5xx); a
      #   3xx (never followed) raises with `kind` "api";
      # - `Manza::ConnectionError` when the first connect fails;
      # - `Manza::Error` (`kind` "api", the stream's status) for a 2xx that
      #   is not `text/event-stream`, a webhook frame without a non-empty
      #   `id`, `event_type`, `event_id` and `body`, or a `listener_closed`
      #   frame whose data is not a JSON object;
      # - `Manza::ArgumentError` when `stream_url` is blank, has no path, or
      #   holds whitespace, control or non-ASCII characters.
      #
      # The stream is always read on the client's base URL: an absolute
      # `stream_url` gives only its path and query, so the API key never
      # leaves the API host (staging answers with a legacy host). A 429, a
      # 5xx or a transport error after the stream first opened is retried.
      # An exception from the block propagates as it is.
      def stream(listener : Response, last_event_id : String? = nil, & : ListenerEvent | ListenerClosed ->) : ListenerClosed
        stream(listener.body, last_event_id) { |item| yield item }
      end

      # :ditto:
      def stream(listener : JSON::Any, last_event_id : String? = nil, & : ListenerEvent | ListenerClosed ->) : ListenerClosed
        stream(listener.as_h?.try(&.["stream_url"]?).try(&.as_s?) || "", last_event_id) { |item| yield item }
      end

      # :ditto:
      def stream(stream_url : String, last_event_id : String? = nil, & : ListenerEvent | ListenerClosed ->) : ListenerClosed
        WebhookListenerStream.new(client, stream_url, last_event_id: last_event_id).each { |item| yield item }
      end
    end
  end
end

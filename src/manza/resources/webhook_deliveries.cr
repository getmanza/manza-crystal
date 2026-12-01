module Manza
  module Resources
    # The deliveries of webhooks to an endpoint, and their retries. A row
    # carries `id`, `endpoint_id`, `event_type`, `event_id` (nil when the
    # payload has none), `status`, `attempts`, `max_attempts`,
    # `response_code`, `response_time_ms`, `next_attempt_at` (pending only),
    # `last_attempted_at`, `completed_at` and `created_at`.
    class WebhookDeliveries < Base
      # Delivery `status` values.
      STATUSES = %w(pending succeeded failed)

      # GET /api/webhook_endpoints/:endpoint_id/deliveries
      #
      # `status`: failed, pending or succeeded; any other raises
      # `Manza::Error` (`kind` "validation", 400, `param` "status"). A
      # deleted endpoint raises `Manza::Error` (`kind` "not_found"). Needs
      # `webhook_endpoints:read`.
      def list(endpoint_id : String, status : String? = nil,
               limit : Int32 = MAX_PER_PAGE, cursor : String? = nil) : Page
        list_page(encode_path("api/webhook_endpoints", endpoint_id, "deliveries"), limit, cursor, {
          "status" => status,
        })
      end

      # GET /api/webhook_deliveries/:id
      #
      # The row plus `payload` (the JSON sent; nil for a
      # `payment.authorization_requested` delivery unless the key holds
      # `transfers:authorize`) and `response_body`.
      def get(id : String) : Response
        http_get(encode_path("api/webhook_deliveries", id))
      end

      # POST /api/webhook_deliveries/:id/retry
      #
      # Queues one more attempt of a failed delivery: 202
      # `{delivery_id, status: "queued"}`. A delivery that is not failed,
      # whose endpoint is disabled, or whose transfer-authorization challenge
      # can no longer be answered raises `Manza::Error` (`kind`
      # "validation", `type` "state_error"), the reason in its message.
      # Needs `webhook_endpoints:write`.
      def retry(id : String) : Response
        http_post(encode_path("api/webhook_deliveries", id, "retry"))
      end
    end
  end
end

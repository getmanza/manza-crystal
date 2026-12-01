module Manza
  # Webhook event type names, for `webhook_endpoints.create(events: ...)`,
  # `webhook_listeners.create(events: ...)` and matching a delivery's
  # `event_type` (the `event` of its payload). The API adds events over
  # time: treat `event_type` as an open string and ignore names you do not
  # handle.
  module WebhookEvents
    # A payment link's card payment was refunded, charged back, or (South
    # Africa only) disputed. `data` carries `payment_link`, `card_topup_id`
    # and `reversal` (see `Manza::Reversal`). Sent only to an endpoint
    # subscribed to the event by name.
    PAYMENT_LINK_REFUNDED       = "payment_link.refunded"
    PAYMENT_LINK_CHARGED_BACK   = "payment_link.charged_back"
    PAYMENT_LINK_DISPUTE_OPENED = "payment_link.dispute_opened"

    # The same for a checkout session: `data` carries `checkout_session`,
    # `card_topup_id` and `reversal`.
    CHECKOUT_SESSION_REFUNDED       = "checkout_session.refunded"
    CHECKOUT_SESSION_CHARGED_BACK   = "checkout_session.charged_back"
    CHECKOUT_SESSION_DISPUTE_OPENED = "checkout_session.dispute_opened"
  end

  # A refund or chargeback on a card payment: the `reversal` of a reversal
  # webhook and each entry of a checkout session's `transaction.reversals`.
  # Fields: `id`, `kind`, `status`, `amount` (a decimal string),
  # `currency_code`, `occurred_at`, `completed_at` (nil while pending) and
  # `resolution` (nil until resolved). `kind`, `status` and `resolution` are
  # open strings: the constants name the values known today, and the API may
  # send others.
  module Reversal
    KIND_REFUND     = "refund"
    KIND_CHARGEBACK = "chargeback"

    STATUS_PENDING   = "pending"
    STATUS_COMPLETED = "completed"
    STATUS_CANCELLED = "cancelled"

    # A chargeback the merchant won (its status is cancelled).
    RESOLUTION_WON = "won"
  end
end

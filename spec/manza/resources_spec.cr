require "../spec_helper"

# Mirror of manza-go's resources_test.go (itself a mirror of manza-ruby's
# spec/manza/resources/*_spec.rb) — same cassettes, same assertions, per
# the cross-language SDK contract.

describe "Entity" do
  it "gets the current entity" do
    with_replay("entity/get") do |client|
      response = client.entity.get
      response.body["id"].as_s?.should_not be_nil
    end
  end
end

describe "Accounts" do
  it "lists, gets, and reads transactions" do
    with_replay("accounts/list", "accounts/get", "accounts/list_transactions", "accounts/get_transaction") do |client|
      page = client.accounts.list
      page.data.should_not be_empty

      account_id = fixture_id("MANZA_FIXTURE_ACCOUNT_ID")
      client.accounts.get(account_id)
      client.accounts.list_transactions(account_id)
      client.accounts.get_transaction(account_id, fixture_id("MANZA_FIXTURE_TRANSACTION_ID"))
    end
  end
end

describe "Customers" do
  it "lists and gets" do
    with_replay("customers/list", "customers/get") do |client|
      client.customers.list

      response = client.customers.get(fixture_id("MANZA_FIXTURE_CUSTOMER_ID"))
      response.body["id"].as_s?.should_not be_nil
    end
  end
end

describe "Invoices" do
  it "lists and gets" do
    with_replay("invoices/list", "invoices/get") do |client|
      page = client.invoices.list
      page.data.should_not be_empty

      client.invoices.get(fixture_id("MANZA_FIXTURE_INVOICE_ID"))
    end
  end

  # Fixed dates keep the recorded body stable (see manza-ruby's
  # invoices_spec.rb for why staging needs these ones).
  it "creates an invoice paid into the account, asking for a payment link" do
    with_replay("invoices/create") do |client|
      response = client.invoices.create(
        customer_id: fixture_id("MANZA_FIXTURE_CUSTOMER_ID"),
        account_id: fixture_id("MANZA_FIXTURE_ACCOUNT_ID"),
        currency_code: "MAD",
        issue_date: "2026-12-01",
        due_date: "2026-12-31",
        generate_payment_link: true,
        items: [
          {description: "SDK fixture line", quantity: 1, unit_price: "100.00"},
        ]
      )
      response.status.should eq(201)
      response.body["id"].as_s?.should_not be_nil
      response.body["generate_payment_link"].as_bool?.should be_true
      response.body["account"]["id"].as_s?.should eq(fixture_id("MANZA_FIXTURE_ACCOUNT_ID"))
    end
  end

  # An invoice is paid into one of the entity's accounts: a create without
  # one is refused as not approvable (`type` "state_error"). An account_id
  # that is not the entity's is refused with `param` "account_id".
  it "raises a validation error when created without an account_id" do
    with_replay("invoices/create_without_account") do |client|
      error = expect_raises(Manza::Error) do
        client.invoices.create(
          customer_id: fixture_id("MANZA_FIXTURE_CUSTOMER_ID"),
          currency_code: "MAD",
          issue_date: "2026-05-03",
          due_date: "2026-06-03",
          items: [
            {description: "SDK fixture line", quantity: 1, unit_price: "100.00"},
          ]
        )
      end
      error.status.should eq(422)
      error.kind.should eq("validation")
      error.type.should eq("state_error")
      # The account refusal, not a date one (also state_error).
      error.param.should be_nil
      error.message.to_s.should match(/compte bancaire|bank account/i)
    end
  end

  # Only a boolean (or "true"/"false"/"1"/"0") is taken: any other text
  # is refused before anything is created.
  it "raises a 400 validation error on a non-boolean generate_payment_link" do
    with_replay("invoices/create_invalid_generate_payment_link") do |client|
      error = expect_raises(Manza::Error) do
        client.invoices.create(
          customer_id: fixture_id("MANZA_FIXTURE_CUSTOMER_ID"),
          account_id: fixture_id("MANZA_FIXTURE_ACCOUNT_ID"),
          currency_code: "MAD",
          issue_date: "2026-05-03",
          due_date: "2026-06-03",
          generate_payment_link: "yes please",
          items: [
            {description: "SDK fixture line", quantity: 1, unit_price: "100.00"},
          ]
        )
      end
      error.status.should eq(400)
      error.kind.should eq("validation")
      error.message.to_s.should contain("generate_payment_link")
    end
  end

  # A reference holds at most 64 characters; a longer one is refused and
  # nothing is created.
  it "raises a validation error with param reference on a reference over 64 characters" do
    with_replay("invoices/create_long_reference") do |client|
      error = expect_raises(Manza::Error) do
        client.invoices.create(
          customer_id: fixture_id("MANZA_FIXTURE_CUSTOMER_ID"),
          account_id: fixture_id("MANZA_FIXTURE_ACCOUNT_ID"),
          currency_code: "MAD",
          issue_date: "2026-12-01",
          due_date: "2026-12-31",
          reference: "R" * 65,
          items: [
            {description: "SDK fixture line", quantity: 1, unit_price: "100.00"},
          ]
        )
      end
      error.status.should eq(422)
      error.kind.should eq("validation")
      error.param.should eq("reference")
    end
  end

  it "updates an invoice's account, notes and payment link" do
    with_replay("invoices/update") do |client|
      response = client.invoices.update(
        fixture_id("MANZA_FIXTURE_INVOICE_ID"),
        account_id: fixture_id("MANZA_FIXTURE_ACCOUNT_ID"),
        notes: "updated by SDK fixture spec",
        generate_payment_link: true
      )
      response.status.should eq(200)
      response.body["notes"].as_s?.should eq("updated by SDK fixture spec")
      response.body["generate_payment_link"].as_bool?.should be_true
      response.body["account"]["id"].as_s?.should eq(fixture_id("MANZA_FIXTURE_ACCOUNT_ID"))
    end
  end

  it "has no create_payment_link: generate_payment_link on create or update replaced it" do
    client = Manza::Client.new(api_key: "test", base_url: "http://127.0.0.1:1")

    client.invoices.responds_to?(:create_payment_link).should be_false
  end
end

describe "PaymentLinks" do
  it "lists, creates, and cancels" do
    with_replay("payment_links/list", "payment_links/get", "payment_links/create", "payment_links/cancel") do |client|
      client.payment_links.list

      response = client.payment_links.create(
        account_id: fixture_id("MANZA_FIXTURE_ACCOUNT_ID"),
        amount: "100.00",
        title: "SDK fixture",
        description: "Created by zazu-ruby fixture spec",
        link_type: "single"
      )
      response.status.should eq(201)

      client.payment_links.cancel(fixture_id("MANZA_FIXTURE_CANCELLABLE_PAYMENT_LINK_ID"))
    end
  end

  # Read-only, so it can share the get cassette.
  it "passes reversed_amount through" do
    with_replay("payment_links/get") do |client|
      response = client.payment_links.get(fixture_id("MANZA_FIXTURE_PAYMENT_LINK_ID"))
      response.body["reversed_amount"].as_s?.should_not be_nil
    end
  end
end

describe "CheckoutSessions" do
  it "creates" do
    with_replay("checkout_sessions/create") do |client|
      response = client.checkout_sessions.create(
        account_id: fixture_id("MANZA_FIXTURE_ACCOUNT_ID"),
        amount: "100.00",
        success_url: "https://example.com/zazu-fixture-success?session_id={CHECKOUT_SESSION_ID}",
        cancel_url: "https://example.com/zazu-fixture-cancel",
        description: "Created by zazu-ruby fixture spec",
        customer_email: "fixture@example.com",
        metadata: {order_id: "ORD-FIXTURE"}
      )
      response.status.should eq(201)
      response.body["id"].as_s?.should_not be_nil
      response.body["url"].as_s?.should_not be_nil
      response.body["status"].as_s?.should eq("open")
    end
  end

  it "gets" do
    with_replay("checkout_sessions/get") do |client|
      response = client.checkout_sessions.get(fixture_id("MANZA_FIXTURE_CHECKOUT_SESSION_ID"))
      response.body["id"].as_s?.should_not be_nil
    end
  end

  # Read-only, so it can share the get cassette. The fixture session is
  # never paid: its `transaction`, and so `transaction.reversals`, is nil.
  it "passes reversed_amount through" do
    with_replay("checkout_sessions/get") do |client|
      response = client.checkout_sessions.get(fixture_id("MANZA_FIXTURE_CHECKOUT_SESSION_ID"))
      response.body["reversed_amount"].as_s?.should_not be_nil
    end
  end
end

describe "WebhookEndpoints" do
  it "lists and gets" do
    with_replay("webhook_endpoints/list", "webhook_endpoints/get") do |client|
      client.webhook_endpoints.list
      client.webhook_endpoints.get(fixture_id("MANZA_FIXTURE_WEBHOOK_ID"))
    end
  end

  # The seeded endpoint has no failed delivery yet (one fails only after
  # ~28h of retries), so this records the answer's shape with count 0.
  it "answers retry_failed with 202 queued and the count it queued" do
    with_replay("webhook_endpoints/retry_failed") do |client|
      response = client.webhook_endpoints.retry_failed(fixture_id("MANZA_FIXTURE_WEBHOOK_ID"))
      response.status.should eq(202)
      response.body.should eq(JSON.parse(%({"status":"queued","count":0})))
    end
  end

  it "raises a state_error on retry_failed for a disabled endpoint" do
    with_replay("webhook_endpoints/retry_failed_disabled") do |client|
      error = expect_raises(Manza::Error) do
        client.webhook_endpoints.retry_failed(fixture_id("MANZA_FIXTURE_DISABLED_WEBHOOK_ID"))
      end
      error.status.should eq(422)
      error.kind.should eq("validation")
      error.type.should eq("state_error")
    end
  end
end

# The seed sends a test ping to MANZA_FIXTURE_WEBHOOK_ID (an example.com URL)
# and keeps its delivery id. A delivery fails only after its last retry,
# about 28h later, so at record time it is pending or succeeded: the retry
# cassette records the refusal, not the 202.
describe "WebhookDeliveries" do
  it "lists the endpoint's deliveries as a Page" do
    with_replay("webhook_deliveries/list") do |client|
      page = client.webhook_deliveries.list(fixture_id("MANZA_FIXTURE_WEBHOOK_ID"), limit: 10)
      page.should be_a(Manza::Page)
      delivery = page.data.find { |d| d["id"].as_s? == fixture_id("MANZA_FIXTURE_WEBHOOK_DELIVERY_ID") }
      delivery = delivery.should_not be_nil
      delivery["endpoint_id"].as_s?.should eq(fixture_id("MANZA_FIXTURE_WEBHOOK_ID"))
      delivery["event_type"].as_s?.should_not be_nil
      delivery["status"].as_s?.should_not be_nil
      delivery["attempts"].as_i?.should_not be_nil
      delivery["max_attempts"].as_i?.should_not be_nil
      delivery.as_h.has_key?("payload").should be_false
    end
  end

  it "raises a validation error with param status on an unknown status" do
    with_replay("webhook_deliveries/list_invalid_status") do |client|
      error = expect_raises(Manza::Error) do
        client.webhook_deliveries.list(fixture_id("MANZA_FIXTURE_WEBHOOK_ID"), status: "bounced")
      end
      error.status.should eq(400)
      error.kind.should eq("validation")
      error.param.should eq("status")
    end
  end

  it "gets the delivery with its payload and response body" do
    with_replay("webhook_deliveries/get") do |client|
      response = client.webhook_deliveries.get(fixture_id("MANZA_FIXTURE_WEBHOOK_DELIVERY_ID"))
      response.body["id"].as_s?.should eq(fixture_id("MANZA_FIXTURE_WEBHOOK_DELIVERY_ID"))
      response.body["payload"].as_h?.should_not be_nil
      response.body.as_h.has_key?("response_body").should be_true
    end
  end

  it "raises a state_error when retrying a delivery that has not failed" do
    with_replay("webhook_deliveries/retry_not_failed") do |client|
      error = expect_raises(Manza::Error) do
        client.webhook_deliveries.retry(fixture_id("MANZA_FIXTURE_WEBHOOK_DELIVERY_ID"))
      end
      error.status.should eq(422)
      error.kind.should eq("validation")
      error.type.should eq("state_error")
      error.message.should eq("Only failed deliveries can be retried")
    end
  end

  # A failed delivery cannot be recorded (see above); the request shape and
  # the 202 body follow getmanza/app spec/requests/api/webhook_deliveries_spec.rb.
  it "posts to the delivery's retry path and returns the queued answer" do
    with_stub(202, %({"delivery_id":"dlv 1","status":"queued"})) do |stub|
      response = stub.client.webhook_deliveries.retry("dlv 1")
      stub.last_method.should eq("POST")
      stub.last_resource.should eq("/api/webhook_deliveries/dlv%201/retry")
      response.status.should eq(202)
      response.body.should eq(JSON.parse(%({"delivery_id":"dlv 1","status":"queued"})))
    end
  end
end

# Listen sessions (beta). There is no list endpoint, so teardown cannot find
# a session: every example that opens one closes it in the same cassette
# (an entity holds at most 10 open sessions, each for 12 hours). The stream
# itself is specced against a local socket in webhook_listener_stream_spec.cr.
describe "WebhookListeners" do
  it "opens a listen session with a stream URL and the key's listen secret" do
    with_replay("webhook_listeners/create") do |client|
      response = client.webhook_listeners.create(events: ["payment_link.paid"], authorizer: false)
      begin
        response.status.should eq(201)
        response.body["id"].as_s?.should_not be_nil
        response.body["events"].should eq(JSON.parse(%(["payment_link.paid"])))
        response.body["authorizer"].as_bool?.should eq(false)
        response.body["expires_at"].as_s?.should_not be_nil
        response.body["signing_secret"].as_s?.should_not be_nil
        response.body["stream_url"].as_s.should match(%r{/api/webhook_listeners/stream/.+\z})
      ensure
        client.webhook_listeners.close(response.body["id"].as_s)
      end
    end
  end

  it "closes the session" do
    with_replay("webhook_listeners/close") do |client|
      id = client.webhook_listeners.create.body["id"].as_s
      client.webhook_listeners.close(id).status.should eq(204)
    end
  end

  it "sends an empty events list (every event) and authorizer false by default" do
    with_stub(201) do |stub|
      stub.client.webhook_listeners.create
      stub.last_method.should eq("POST")
      stub.last_resource.should eq("/api/webhook_listeners")
      stub.last_body.should eq(%({"events":[],"authorizer":false}))
    end
  end

  it "names the scope every listen call needs" do
    Manza::Resources::WebhookListeners::SCOPE.should eq("webhook_listeners:write")
  end

  it "reads the stream_url of the create response, as its body, the Response or the URL itself" do
    closed_frame = SseStubServer.frame(event: "listener_closed", data: %({"id":"whl_1","reason":"revoked"}))
    path = "/api/webhook_listeners/stream/signed-token"
    with_sse_server(SseStubServer.stream(closed_frame), SseStubServer.stream(closed_frame), SseStubServer.stream(closed_frame)) do |server|
      client = Manza::Client.new(api_key: "sk_test_stream", base_url: server.url)
      body = JSON.parse(%({"stream_url":#{path.to_json}}))
      response = Manza::Response.new(201, nil, body, body.to_json)

      results = [
        client.webhook_listeners.stream(body) { },
        client.webhook_listeners.stream(response) { },
        client.webhook_listeners.stream(path) { },
      ]

      results.should eq([Manza::ListenerClosed.new("whl_1", "revoked")] * 3)
      server.requests.map(&.path).should eq([path] * 3)
    end
  end
end

describe "WebhookEvents" do
  it "names the reversal events" do
    {
      Manza::WebhookEvents::PAYMENT_LINK_REFUNDED           => "payment_link.refunded",
      Manza::WebhookEvents::PAYMENT_LINK_CHARGED_BACK       => "payment_link.charged_back",
      Manza::WebhookEvents::PAYMENT_LINK_DISPUTE_OPENED     => "payment_link.dispute_opened",
      Manza::WebhookEvents::CHECKOUT_SESSION_REFUNDED       => "checkout_session.refunded",
      Manza::WebhookEvents::CHECKOUT_SESSION_CHARGED_BACK   => "checkout_session.charged_back",
      Manza::WebhookEvents::CHECKOUT_SESSION_DISPUTE_OPENED => "checkout_session.dispute_opened",
    }.each { |constant, name| constant.should eq(name) }
  end

  it "names the known reversal kind, status and resolution values as open strings" do
    {Manza::Reversal::KIND_REFUND, Manza::Reversal::KIND_CHARGEBACK}.should eq({"refund", "chargeback"})
    {Manza::Reversal::STATUS_PENDING, Manza::Reversal::STATUS_COMPLETED, Manza::Reversal::STATUS_CANCELLED}
      .should eq({"pending", "completed", "cancelled"})
    Manza::Reversal::RESOLUTION_WON.should eq("won")
  end
end

describe "Payments" do
  it "creates a draft carrying the client_reference and the transfer_method" do
    with_replay("payments/create") do |client|
      response = client.payments.create(
        account_id: fixture_id("MANZA_FIXTURE_ACCOUNT_ID"),
        beneficiary_id: fixture_id("MANZA_FIXTURE_BENEFICIARY_ID"),
        amount: "10.00",
        payment_reference: "SDK fixture",
        internal_notes: "[zazu-ruby-fixture] create spec - do not approve",
        client_reference: fixture_id("MANZA_FIXTURE_CLIENT_REFERENCE"),
        transfer_method: "standard"
      )
      response.status.should eq(201)
      # Awaiting approval — the API never executes a transfer itself.
      response.body["status"].as_s?.should eq("requested")
      response.body["client_reference"].as_s?.should eq(fixture_id("MANZA_FIXTURE_CLIENT_REFERENCE"))
      response.body["transfer_method"].as_s?.should eq("standard")
      # Inside the envelope: the challenge went to the authorizer.
      response.body["authorization"]["status"].as_s?.should eq("pending")
      response.body["transfer"].raw.should be_nil
    end
  end

  it "raises ConflictError naming the existing draft on a duplicate client_reference" do
    with_replay("payments/create_duplicate") do |client|
      error = expect_raises(Manza::ConflictError) do
        client.payments.create(
          account_id: fixture_id("MANZA_FIXTURE_ACCOUNT_ID"),
          beneficiary_id: fixture_id("MANZA_FIXTURE_BENEFICIARY_ID"),
          amount: "10.00",
          client_reference: fixture_id("MANZA_FIXTURE_AUTHORIZABLE_CLIENT_REFERENCE")
        )
      end
      error.status.should eq(409)
      error.kind.should eq("conflict")
      error.type.should eq("duplicate_client_reference")
      error.payment_id.should eq(fixture_id("MANZA_FIXTURE_AUTHORIZABLE_DRAFT_ID"))
    end
  end

  it "raises a validation error on transfer_method when the market does not offer it" do
    with_replay("payments/create_invalid_transfer_method") do |client|
      error = expect_raises(Manza::Error) do
        client.payments.create(
          account_id: fixture_id("MANZA_FIXTURE_ACCOUNT_ID"),
          beneficiary_id: fixture_id("MANZA_FIXTURE_BENEFICIARY_ID"),
          amount: "10.00",
          transfer_method: "carrier_pigeon"
        )
      end
      error.status.should eq(422)
      error.kind.should eq("validation")
      error.param.should eq("transfer_method")
    end
  end

  it "gets a draft" do
    with_replay("payments/get") do |client|
      got = client.payments.get(fixture_id("MANZA_FIXTURE_TRANSFER_DRAFT_ID"))
      got.body["id"].as_s?.should_not be_nil
      got.body.as_h.has_key?("status").should be_true
      got.body.as_h.has_key?("transfer").should be_true
    end
  end

  it "gets a draft refused at create time, with its refusal_reason" do
    with_replay("payments/get_refused") do |client|
      got = client.payments.get(fixture_id("MANZA_FIXTURE_REFUSED_DRAFT_ID"))
      got.body["id"].as_s?.should eq(fixture_id("MANZA_FIXTURE_REFUSED_DRAFT_ID"))
      got.body["authorization"]["status"].as_s?.should eq("refused")
      got.body["authorization"]["refusal_reason"].as_s?.should eq("over_transfer_limit")
    end
  end

  it "refuses a blank signature locally, without calling the API" do
    # Nothing listens on port 1: reaching HTTP would raise ConnectionError.
    client = Manza::Client.new(api_key: "test", base_url: "http://127.0.0.1:1")

    expect_raises(Manza::ArgumentError, /signature/) do
      client.payments.authorize("draft", "auth", " ")
    end
    expect_raises(Manza::ArgumentError, /signature/) do
      client.payments.authorize("draft", "auth", "")
    end
  end

  it "raises ValidationError invalid_signature on a bad signature" do
    with_replay("payments/authorize_bad_signature", ignore_signature: true) do |client|
      error = expect_raises(Manza::Error) do
        client.payments.authorize(
          fixture_id("MANZA_FIXTURE_BAD_SIGNATURE_DRAFT_ID"),
          fixture_id("MANZA_FIXTURE_BAD_SIGNATURE_AUTHORIZATION_ID"),
          "0" * 64
        )
      end
      error.kind.should eq("validation")
      error.type.should eq("invalid_signature")
    end
  end

  it "raises forbidden same_key_forbidden when the creating key authorizes" do
    with_replay("payments/authorize_same_key", ignore_signature: true) do |client|
      error = expect_raises(Manza::Error) do
        client.payments.authorize(
          fixture_id("MANZA_FIXTURE_AUTHORIZABLE_DRAFT_ID"),
          fixture_id("MANZA_FIXTURE_AUTHORIZABLE_AUTHORIZATION_ID"),
          "0" * 64
        )
      end
      error.kind.should eq("forbidden")
      error.type.should eq("same_key_forbidden")
    end
  end

  # The seeded drafts send `transfer_method: "standard"` (MA's base rail,
  # always offered), so the v2 input signs that rail. The recorded
  # signature is scrubbed, so these cassettes match without it; the shared
  # vectors in transfer_authorization_spec.cr prove the v2 input.
  it "authorizes (executes) a draft" do
    with_replay("payments/authorize", ignore_signature: true) do |client|
      draft_id = fixture_id("MANZA_FIXTURE_AUTHORIZABLE_DRAFT_ID")
      input = Manza::TransferAuthorization.signature_input(
        draft_id,
        fixture_id("MANZA_FIXTURE_AUTHORIZABLE_NONCE"),
        "10.0",
        "MAD",
        fixture_id("MANZA_FIXTURE_ACCOUNT_ID"),
        Manza::TransferAuthorization.payee_for(
          external_account_id: fixture_id("MANZA_FIXTURE_TRUSTED_EXTERNAL_ACCOUNT_ID")
        ),
        fixture_id("MANZA_FIXTURE_AUTHORIZABLE_CLIENT_REFERENCE"),
        transfer_method: "standard"
      )

      response = client.payments.authorize(
        draft_id,
        fixture_id("MANZA_FIXTURE_AUTHORIZABLE_AUTHORIZATION_ID"),
        Manza::TransferAuthorization.sign("replay-secret", input)
      )
      response.status.should eq(200)
      response.body["id"].as_s?.should eq(draft_id)
      response.body["authorization"]["status"].as_s?.should eq("authorized")
    end
  end

  # The fresh bank account was never trusted; with "Approve transfers to
  # new payees" on, the authorizer approves it and the signature trusts it.
  it "authorizes a draft to a new payee" do
    with_replay("payments/authorize_new_payee", ignore_signature: true) do |client|
      draft_id = fixture_id("MANZA_FIXTURE_NEW_PAYEE_DRAFT_ID")
      input = Manza::TransferAuthorization.signature_input(
        draft_id,
        fixture_id("MANZA_FIXTURE_NEW_PAYEE_NONCE"),
        "10.0",
        "MAD",
        fixture_id("MANZA_FIXTURE_ACCOUNT_ID"),
        Manza::TransferAuthorization.payee_for(external_account_id: fixture_id("MANZA_FIXTURE_EXTERNAL_ACCOUNT_ID")),
        fixture_id("MANZA_FIXTURE_NEW_PAYEE_CLIENT_REFERENCE"),
        transfer_method: "standard"
      )

      response = client.payments.authorize(
        draft_id,
        fixture_id("MANZA_FIXTURE_NEW_PAYEE_AUTHORIZATION_ID"),
        Manza::TransferAuthorization.sign("replay-secret", input)
      )
      response.status.should eq(200)
      response.body["id"].as_s?.should eq(draft_id)
      response.body["authorization"]["status"].as_s?.should eq("authorized")
    end
  end

  it "declines the challenge" do
    with_replay("payments/decline") do |client|
      response = client.payments.decline(
        fixture_id("MANZA_FIXTURE_DECLINABLE_DRAFT_ID"),
        fixture_id("MANZA_FIXTURE_DECLINABLE_AUTHORIZATION_ID"),
        "SDK fixture"
      )
      response.status.should eq(200)
      response.body["id"].as_s?.should eq(fixture_id("MANZA_FIXTURE_DECLINABLE_AUTHORIZATION_ID"))
      response.body["status"].as_s?.should eq("declined")
      response.body["declined_at"].as_s?.should_not be_nil
    end
  end
end

describe "TransferDrafts (deprecated)" do
  it "is the payments resource, so it calls /api/payments" do
    client = Manza::Client.new(api_key: "test", base_url: "http://127.0.0.1:1")

    client.transfer_drafts.should be(client.payments)
  end

  it "keeps the constant, naming the same class" do
    Manza::Resources::TransferDrafts.should eq(Manza::Resources::Payments)
  end

  it "replays the payments cassettes" do
    with_replay("payments/get") do |client|
      client.transfer_drafts.get(fixture_id("MANZA_FIXTURE_TRANSFER_DRAFT_ID")).status.should eq(200)
    end
  end
end

describe "TransferAuthorizer" do
  it "returns the enrolled authorizer's status, limits and usage" do
    with_replay("transfer_authorizer/get") do |client|
      response = client.transfer_authorizer.get
      response.status.should eq(200)
      response.body["status"].as_s?.should eq("active")
      response.body["suspension_reason"].raw.should be_nil
      response.body["currency_code"].as_s?.should eq("MAD")
      %w[per_transfer_limit daily_limit daily_authorized_total secret_expires_at webhook_endpoint_id enrolled_at].each do |key|
        response.body.as_h.has_key?(key).should be_true
      end
      # "Approve transfers to new payees" is on for the fixture entity.
      response.body["trust_new_payees"].as_bool?.should be_true
      response.body["new_payee_limit"].as_s?.should_not be_nil
    end
  end

  it "raises not_found when no authorizer is enrolled" do
    body = %({"error":{"type":"not_found","message":"No transfer authorizer is enrolled"}})
    with_stub(404, body) do |stub|
      error = expect_raises(Manza::Error) { stub.client.transfer_authorizer.get }
      error.kind.should eq("not_found")
      stub.last_method.should eq("GET")
      stub.last_resource.should eq("/api/transfer_authorizer")
    end
  end
end

describe "Beneficiaries" do
  it "lists (with embedded external_accounts) and gets" do
    with_replay("beneficiaries/list", "beneficiaries/get") do |client|
      page = client.beneficiaries.list
      page.data.should_not be_empty
      page.data.first["external_accounts"].as_a?.should_not be_nil

      response = client.beneficiaries.get(fixture_id("MANZA_FIXTURE_BENEFICIARY_ID"))
      response.body["id"].as_s?.should_not be_nil
    end
  end

  it "creates a beneficiary" do
    with_replay("beneficiaries/create") do |client|
      response = client.beneficiaries.create(
        beneficiary_type: "business",
        company_name: "Manza Fixture Beneficiary spec",
        email: "fixture-beneficiary-spec@example.com"
      )
      response.status.should eq(201)
      response.body["beneficiary_type"].as_s?.should eq("business")
      response.body["external_accounts"].as_a.should be_empty
    end
  end

  it "lists the beneficiary's bank accounts as a Page" do
    with_replay("beneficiaries/list_external_accounts") do |client|
      page = client.beneficiaries.list_external_accounts(fixture_id("MANZA_FIXTURE_CREATED_BENEFICIARY_ID"))
      page.should be_a(Manza::Page)
      page.data.first["id"].as_s?.should eq(fixture_id("MANZA_FIXTURE_EXTERNAL_ACCOUNT_ID"))
      page.data.first["account_number"].as_s?.should_not be_nil
      page.has_more.should be_false
    end
  end

  it "gets a single bank account" do
    with_replay("beneficiaries/get_external_account") do |client|
      response = client.beneficiaries.get_external_account(
        fixture_id("MANZA_FIXTURE_CREATED_BENEFICIARY_ID"),
        fixture_id("MANZA_FIXTURE_EXTERNAL_ACCOUNT_ID")
      )
      response.body["id"].as_s?.should eq(fixture_id("MANZA_FIXTURE_EXTERNAL_ACCOUNT_ID"))
      response.body.as_h.has_key?("default").should be_true
    end
  end

  # Recorded after the new-payee authorize: its signature trusted the payee.
  it "shows the new payee's bank account as trusted afterwards" do
    with_replay("beneficiaries/get_external_account_trusted") do |client|
      response = client.beneficiaries.get_external_account(
        fixture_id("MANZA_FIXTURE_CREATED_BENEFICIARY_ID"),
        fixture_id("MANZA_FIXTURE_EXTERNAL_ACCOUNT_ID")
      )
      response.body["id"].as_s?.should eq(fixture_id("MANZA_FIXTURE_EXTERNAL_ACCOUNT_ID"))
      response.body["trusted"].as_bool?.should be_true
    end
  end

  it "adds a bank account to the beneficiary" do
    with_replay("beneficiaries/create_external_account") do |client|
      response = client.beneficiaries.create_external_account(
        fixture_id("MANZA_FIXTURE_CREATED_BENEFICIARY_ID"),
        account_number: fixture_id("MANZA_FIXTURE_NEW_ACCOUNT_NUMBER"),
        name: "Fixture Secondary Account"
      )
      response.status.should eq(201)
      response.body["name"].as_s?.should eq("Fixture Secondary Account")
      response.body["default"].as_bool?.should eq(false)
    end
  end
end

describe "PayeeTrustRequests" do
  it "files a pending trust request" do
    with_replay("payee_trust_requests/create") do |client|
      response = client.payee_trust_requests.create([fixture_id("MANZA_FIXTURE_EXTERNAL_ACCOUNT_ID")])
      response.status.should eq(201)
      response.body["status"].as_s?.should eq("pending")
      response.body["external_account_ids"].as_a.map(&.as_s).should eq([fixture_id("MANZA_FIXTURE_EXTERNAL_ACCOUNT_ID")])
    end
  end

  it "gets a trust request" do
    with_replay("payee_trust_requests/get") do |client|
      response = client.payee_trust_requests.get(fixture_id("MANZA_FIXTURE_PAYEE_TRUST_REQUEST_ID"))
      response.body["id"].as_s?.should eq(fixture_id("MANZA_FIXTURE_PAYEE_TRUST_REQUEST_ID"))
      response.body["resolved_at"].raw.should be_nil
    end
  end
end

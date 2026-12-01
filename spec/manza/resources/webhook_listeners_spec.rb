# frozen_string_literal: true

require "spec_helper"

# Listen sessions (beta). There is no list endpoint, so teardown cannot find
# a session: every example that opens one closes it in the same cassette
# (an entity holds at most 10 open sessions, each for 12 hours). The stream
# itself is specced against a local socket in webhook_listener_stream_spec.rb.
RSpec.describe Manza::Resources::WebhookListeners do
  let(:client) { manza_client }

  describe "#create", vcr: { cassette_name: "webhook_listeners/create" } do
    it "opens a listen session with a stream URL and the key's listen secret" do
      response = client.webhook_listeners.create(events: ["payment_link.paid"], authorizer: false)

      expect(response.status).to eq(201)
      # Recording sees the real secret and token; the cassette holds placeholders.
      expect(response.body).to include("id" => String, "events" => ["payment_link.paid"], "authorizer" => false,
                                       "expires_at" => String, "signing_secret" => String)
      expect(response.body["stream_url"]).to match(%r{/api/webhook_listeners/stream/[^/]+\z})
    ensure
      client.webhook_listeners.close(response.body["id"]) if response&.success?
    end
  end

  describe "#close", vcr: { cassette_name: "webhook_listeners/close" } do
    it "closes the session" do
      id = client.webhook_listeners.create.body["id"]
      closed = client.webhook_listeners.close(id)

      expect(closed.status).to eq(204)
    ensure
      # A session left open holds one of the entity's 10 slots for 12 hours.
      client.webhook_listeners.close(id) if id && !closed&.success?
    end
  end

  describe "#create request body" do
    let(:client) { Manza::Client.new(api_key: "k", base_url: "https://staging.manza.example") }

    it "sends an empty events list (every event) and authorizer false by default" do
      stub = stub_request(:post, "https://staging.manza.example/api/webhook_listeners")
             .with(body: { events: [], authorizer: false }.to_json)
             .to_return(status: 201, body: "{}", headers: { "Content-Type" => "application/json" })

      client.webhook_listeners.create

      expect(stub).to have_been_requested
    end
  end

  describe "#stream" do
    let(:closed_frame) { SseStubServer.frame(event: "listener_closed", data: { id: "whl_1", reason: "revoked" }) }

    around do |example|
      VCR.turned_off do
        WebMock.disable!
        Timeout.timeout(10) { example.run }
      ensure
        WebMock.enable!
      end
    end

    it "reads the stream_url of the create response, as a Hash, a Response or the URL itself" do
      server = SseStubServer.new(*Array.new(3) { SseStubServer.stream(closed_frame) })
      client = Manza::Client.new(api_key: "sk_test_stream", base_url: server.base_url)
      path = "/api/webhook_listeners/stream/signed-token"
      response = Manza::Response.new(Struct.new(:status, :headers, :body).new(201, {}, { "stream_url" => path }))

      results = [{ "stream_url" => path }, response, path].map { |listener| client.webhook_listeners.stream(listener) { nil } }

      expect(results).to all(eq(Manza::ListenerClosed.new(id: "whl_1", reason: "revoked")))
      expect(server.requests.map { |r| r[:path] }).to eq([path] * 3)
    ensure
      server&.stop
    end
  end
end

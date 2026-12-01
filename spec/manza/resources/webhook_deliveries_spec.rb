# frozen_string_literal: true

require "spec_helper"

# The seed sends a test ping to MANZA_FIXTURE_WEBHOOK_ID (an example.com URL)
# and keeps its delivery id. A delivery fails only after its last retry,
# about 28h later, so at record time it is pending or succeeded: the retry
# cassette records the refusal, not the 202.
RSpec.describe Manza::Resources::WebhookDeliveries do
  let(:client) { manza_client }

  describe "#list", **AWAITING_RECORD, vcr: { cassette_name: "webhook_deliveries/list" } do
    it "returns a Page of the endpoint's deliveries" do
      page = client.webhook_deliveries.list(fixture_id("MANZA_FIXTURE_WEBHOOK_ID"), limit: 10)

      expect(page).to be_a(Manza::Page)
      delivery = page.data.find { |d| d["id"] == fixture_id("MANZA_FIXTURE_WEBHOOK_DELIVERY_ID") }
      expect(delivery).to include("endpoint_id" => fixture_id("MANZA_FIXTURE_WEBHOOK_ID"), "event_type" => String,
                                  "status" => String, "attempts" => Integer, "max_attempts" => Integer)
      expect(delivery).not_to have_key("payload")
    end
  end

  describe "#list with an unknown status", **AWAITING_RECORD,
           vcr: { cassette_name: "webhook_deliveries/list_invalid_status" } do
    it "raises ValidationError with param status" do
      expect { client.webhook_deliveries.list(fixture_id("MANZA_FIXTURE_WEBHOOK_ID"), status: "bounced") }
        .to raise_error(Manza::ValidationError) { |e|
          expect(e.status).to eq(400)
          expect(e.param).to eq("status")
        }
    end
  end

  describe "#get", **AWAITING_RECORD, vcr: { cassette_name: "webhook_deliveries/get" } do
    it "returns the delivery with its payload and response body" do
      response = client.webhook_deliveries.get(fixture_id("MANZA_FIXTURE_WEBHOOK_DELIVERY_ID"))

      expect(response.body["id"]).to eq(fixture_id("MANZA_FIXTURE_WEBHOOK_DELIVERY_ID"))
      expect(response.body["payload"]).to be_a(Hash)
      expect(response.body).to have_key("response_body")
    end
  end

  describe "#retry on a delivery that has not failed", **AWAITING_RECORD,
           vcr: { cassette_name: "webhook_deliveries/retry_not_failed" } do
    it "raises ValidationError with type state_error" do
      expect { client.webhook_deliveries.retry(fixture_id("MANZA_FIXTURE_WEBHOOK_DELIVERY_ID")) }
        .to raise_error(Manza::ValidationError) { |e|
          expect(e.status).to eq(422)
          expect(e.type).to eq("state_error")
          expect(e.message).to eq("Only failed deliveries can be retried")
        }
    end
  end

  # A failed delivery cannot be recorded (see above); the request shape and
  # the 202 body follow getmanza/app spec/requests/api/webhook_deliveries_spec.rb.
  describe "#retry" do
    it "posts to the delivery's retry path and returns the queued answer" do
      client = Manza::Client.new(api_key: "k", base_url: "https://staging.manza.example")
      stub = stub_request(:post, "https://staging.manza.example/api/webhook_deliveries/dlv%201/retry")
             .to_return(status: 202, body: { delivery_id: "dlv 1", status: "queued" }.to_json,
                        headers: { "Content-Type" => "application/json" })

      response = client.webhook_deliveries.retry("dlv 1")

      expect(stub).to have_been_requested
      expect(response.status).to eq(202)
      expect(response.body).to eq("delivery_id" => "dlv 1", "status" => "queued")
    end
  end
end

# frozen_string_literal: true

require "spec_helper"

# The before_record scrubbers in spec/support/vcr.rb: what they leave in a
# cassette is what every other SDK replays, so a leak here is public.
RSpec.describe SENSITIVE_FIELD_PLACEHOLDERS do
  it "keeps a listen session's stream URL but drops its signed token" do
    body = { "id" => "whl_1", "stream_url" => "https://ma.manza.dev/api/webhook_listeners/stream/eyJfcmFp/bHMi+Ig==--a1b2c3?x=1",
             "signing_secret" => "whsec_listen_real" }

    expect(scrub_sensitive_fields!(body)).to be(true)
    expect(body).to eq("id" => "whl_1", "stream_url" => "https://ma.manza.dev/api/webhook_listeners/stream/<STREAM_TOKEN>",
                       "signing_secret" => "<WEBHOOK_SIGNING_SECRET>")
  end

  it "replaces a stream URL off the listen mount whole" do
    body = { "stream_url" => "https://ma.manza.dev/streams/eyJfcmFp--a1b2c3" }

    scrub_sensitive_fields!(body)

    expect(body).to eq("stream_url" => "<STREAM_URL>")
  end

  it "replaces a URL whole when the listen mount appears only in its query" do
    body = { "stream_url" => "https://ma.manza.dev/other/secret-path?next=/webhook_listeners/stream/abc" }

    scrub_sensitive_fields!(body)

    expect(body).to eq("stream_url" => "<STREAM_URL>")
  end

  it "reports no change for an already scrubbed stream URL" do
    body = { "stream_url" => "https://ma.manza.dev/api/webhook_listeners/stream/<STREAM_TOKEN>" }

    expect(scrub_sensitive_fields!(body)).to be(false)
  end
end

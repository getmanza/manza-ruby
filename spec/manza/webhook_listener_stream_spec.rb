# frozen_string_literal: true

require "spec_helper"

# The listen stream against a real local socket (spec/support/sse_stub_server.rb):
# VCR cannot record server-sent events. Only create and close have cassettes.
RSpec.describe Manza::WebhookListenerStream do
  let(:token_path) { "/api/webhook_listeners/stream/signed-token" }
  let(:body_json) { '{"event":"payment_link.paid","event_id":"evt_1","data":{"id":"pl_1"}}' }
  let(:webhook_data) { { id: "dlv_1", event_type: "payment_link.paid", event_id: "evt_1", body: body_json } }
  let(:closed_frame) { SseStubServer.frame(event: "listener_closed", data: { id: "whl_1", reason: "closed" }) }
  let(:servers) { [] }

  around do |example|
    VCR.turned_off do
      WebMock.disable!
      Timeout.timeout(10) { example.run }
    ensure
      WebMock.enable!
      servers.each(&:stop)
    end
  end

  def serve(*scripts)
    SseStubServer.new(*scripts).tap { |server| servers << server }
  end

  def client_for(server, **options)
    Manza::Client.new(api_key: "sk_test_stream", base_url: server.base_url, **options)
  end

  def stream_for(server, url: token_path, **options)
    described_class.new(client_for(server), url, **options).tap { |stream| allow(stream).to receive(:sleep) }
  end

  def webhook_frame(stream_id:, **overrides)
    SseStubServer.frame(event: "webhook", id: stream_id, data: webhook_data.merge(overrides))
  end

  it "yields webhook frames with the raw body, skipping heartbeats and other events" do
    server = serve(SseStubServer.stream(
                     ": heartbeat\n\n",
                     SseStubServer.frame(event: "pgbus:connected", data: { queue: "whl_x" }),
                     webhook_frame(stream_id: "41"),
                     closed_frame
                   ))

    events = stream_for(server).each.to_a

    expect(events.first).to eq(
      Manza::ListenerEvent.new(id: "dlv_1", event_type: "payment_link.paid", event_id: "evt_1", body: body_json, stream_id: "41")
    )
    expect(events.last).to eq(Manza::ListenerClosed.new(id: "whl_1", reason: "closed"))
    expect(events.size).to eq(2)
  end

  it "sends the API key and asks for an event stream, with no Last-Event-ID on a fresh start" do
    server = serve(SseStubServer.stream(closed_frame))
    client = client_for(server, api_version: "2026-11-13")

    described_class.new(client, token_path).each { nil }

    request = server.requests.first
    expect(request).to include(path: token_path, "authorization" => "Bearer sk_test_stream",
                               "accept" => "text/event-stream", "manza-version" => "2026-11-13",
                               "accept-encoding" => "identity")
    expect(request).not_to have_key("last-event-id")
  end

  it "resumes after a given last_event_id" do
    server = serve(SseStubServer.stream(closed_frame))

    stream_for(server, last_event_id: "17").each { nil }

    expect(server.requests.first["last-event-id"]).to eq("17")
  end

  it "yields each frame as it arrives, before the connection ends, even when split across writes" do
    gate = Queue.new
    frame = webhook_frame(stream_id: "1")
    server = serve(lambda do |socket|
      socket.write(SseStubServer::STREAM_HEADER)
      socket.write(frame[0, 20])
      socket.flush
      sleep 0.05
      socket.write(frame[20..])
      socket.flush
      gate.pop
      socket.write(closed_frame)
    end)

    seen = []
    stream_for(server).each do |event|
      seen << event.class
      gate << :go if event.is_a?(Manza::ListenerEvent)
    end

    expect(seen).to eq([Manza::ListenerEvent, Manza::ListenerClosed])
  end

  it "returns the listener_closed frame and does not reconnect" do
    server = serve(SseStubServer.stream(closed_frame))

    result = stream_for(server).each { nil }

    expect(result).to eq(Manza::ListenerClosed.new(id: "whl_1", reason: "closed"))
    expect(server.requests.size).to eq(1)
  end

  it "reconnects after a drop with the last complete frame's id, re-delivering a frame cut off mid-way" do
    server = serve(
      SseStubServer.stream(webhook_frame(stream_id: "1"), "id: 2\nevent: webhook\ndata: {\"id\":"),
      SseStubServer.stream(webhook_frame(stream_id: "2", id: "dlv_2"), closed_frame)
    )
    stream = stream_for(server)

    ids = stream.each.filter_map { |event| event.stream_id if event.is_a?(Manza::ListenerEvent) }

    expect(ids).to eq(%w[1 2])
    expect(server.requests.map { |r| r["last-event-id"] }).to eq([nil, "1"])
    # The first connection delivered a webhook, so the backoff stays at its start.
    expect(stream).to have_received(:sleep).with(0.5).once
  end

  it "backs off, doubling, through drops, a 429's Retry-After and a 5xx once the stream has opened" do
    server = serve(
      SseStubServer.stream(": heartbeat\n\n"),
      SseStubServer.stream(": heartbeat\n\n"),
      SseStubServer.status(429, body: { error: { type: "rate_limit_error", message: "Slow down" } },
                                headers: { "Retry-After" => "3" }),
      SseStubServer.status(503, body: { error: { message: "Unavailable" } }),
      SseStubServer.stream(closed_frame)
    )
    stream = stream_for(server)
    waits = []
    allow(stream).to receive(:sleep) { |seconds| waits << seconds }

    stream.each { nil }

    # A connection that drops at once, with no webhook, does not reset it.
    expect(waits).to eq([0.5, 1.0, 3, 4.0])
    expect(server.requests.size).to eq(5)
  end

  it "raises the mapped error when the first connect is refused, without retrying" do
    server = serve(SseStubServer.status(403, body: { error: { type: "forbidden_error", message: "Stream refused" } }))

    expect { stream_for(server).each { nil } }.to raise_error(Manza::ForbiddenError) { |e|
      expect(e.status).to eq(403)
      expect(e.message).to eq("Stream refused")
    }
    expect(server.requests.size).to eq(1)
  end

  it "raises the mapped error when a reconnect is refused" do
    server = serve(
      SseStubServer.stream(webhook_frame(stream_id: "1")),
      SseStubServer.status(404, body: { error: { type: "not_found_error", message: "Not found" } })
    )

    expect { stream_for(server).each { nil } }.to raise_error(Manza::NotFoundError)
  end

  it "raises ConnectionError when the first connect fails" do
    closed = TCPServer.new("127.0.0.1", 0)
    port = closed.addr[1]
    closed.close
    client = Manza::Client.new(api_key: "sk_test_stream", base_url: "http://127.0.0.1:#{port}")

    expect { described_class.new(client, token_path).each { nil } }.to raise_error(Manza::ConnectionError)
  end

  # Net::HTTP retries an idempotent request once by itself; the stream must
  # not, or a drop mid-body re-sends the GET without Last-Event-ID and
  # repeats frames (net-http below 0.5 retries there too).
  it "never lets Net::HTTP re-send the request on its own" do
    hang_up = ->(_socket) {}
    server = serve(hang_up, hang_up)

    expect { stream_for(server).each { nil } }.to raise_error(Manza::ConnectionError)
    expect(server.requests.size).to eq(1)
  end

  it "refuses a 2xx that is not an event stream, without retrying" do
    server = serve(SseStubServer.status(200, body: { ok: true }))

    expect { stream_for(server).each { nil } }.to raise_error(Manza::Error, %r{not text/event-stream}) { |e|
      expect(e).not_to be_a(Manza::ConnectionError)
    }
    expect(server.requests.size).to eq(1)
  end

  it "never follows a redirect" do
    server = serve(SseStubServer.status(302, headers: { "Location" => "https://elsewhere.example/stream" }))

    expect { stream_for(server).each { nil } }.to raise_error(Manza::Error) { |e| expect(e.status).to eq(302) }
    expect(server.requests.size).to eq(1)
  end

  it "raises on a webhook frame without a body" do
    server = serve(SseStubServer.stream(SseStubServer.frame(event: "webhook", id: "9", data: webhook_data.except(:body))))

    expect { stream_for(server).each { nil } }.to raise_error(Manza::Error, /malformed webhook frame "9"/)
  end

  it "accepts an absolute stream_url on the API host" do
    server = serve(SseStubServer.stream(closed_frame))

    stream_for(server, url: "#{server.base_url}#{token_path}").each { nil }

    expect(server.requests.first[:path]).to eq(token_path)
  end

  it "raises on a webhook frame with an empty body" do
    server = serve(SseStubServer.stream(SseStubServer.frame(event: "webhook", id: "9", data: webhook_data.merge(body: ""))))

    expect { stream_for(server).each { nil } }.to raise_error(Manza::Error, /malformed webhook frame "9"/)
  end

  it "raises on a listener_closed frame whose data is not JSON" do
    server = serve(SseStubServer.stream(SseStubServer.frame(event: "listener_closed", data: "not json")))

    expect { stream_for(server).each { nil } }.to raise_error(Manza::Error, /malformed frame/)
  end

  it "refuses a stream_url with only a query" do
    server = serve

    expect { stream_for(server, url: "https://elsewhere.example?token=1").each { nil } }.to raise_error(Manza::ArgumentError)
    expect { stream_for(server, url: "?token=1").each { nil } }.to raise_error(Manza::ArgumentError)
    expect(server.requests).to be_empty
  end

  it "reads an absolute stream_url's path on the API host, never sending the key to its host" do
    server = serve(SseStubServer.stream(closed_frame))

    stream_for(server, url: "https://elsewhere.example#{token_path}?resume=1").each { nil }

    expect(server.requests.first).to include(path: "#{token_path}?resume=1", "authorization" => "Bearer sk_test_stream")
  end

  it "refuses a stream_url without a path" do
    server = serve

    expect { stream_for(server, url: "https://elsewhere.example").each { nil } }.to raise_error(Manza::ArgumentError)
    expect(server.requests).to be_empty
  end

  it "lets an exception from the block propagate as it is, without reconnecting" do
    server = serve(SseStubServer.stream(webhook_frame(stream_id: "1")))

    forward = ->(_event) { raise IOError, "local forward failed" }

    expect { stream_for(server).each(&forward) }.to raise_error(IOError, "local forward failed")
    expect(server.requests.size).to eq(1)
  end

  it "returns an Enumerator without a block" do
    server = serve(SseStubServer.stream(webhook_frame(stream_id: "1"), closed_frame))

    expect(stream_for(server).each.first.id).to eq("dlv_1")
  end
end

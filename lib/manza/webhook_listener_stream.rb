# frozen_string_literal: true

require "json"
require "net/http"
require "openssl"
require "uri"

module Manza
  # One `webhook` frame of a listen session's stream (beta). `id` is the
  # delivery id, `body` the exact JSON text to forward (never re-serialize
  # it: a signature covers these bytes), and `stream_id` the frame's SSE id,
  # which `last_event_id:` resumes after.
  ListenerEvent = Data.define(:id, :event_type, :event_id, :body, :stream_id)

  # The `listener_closed` frame that ends a listen session's stream (beta).
  # `reason` is an open string: `closed`, `revoked` or `key_changed` today.
  ListenerClosed = Data.define(:id, :reason)

  # Reads a listen session's server-sent event stream (beta). Built by
  # {Resources::WebhookListeners#stream}; see there for the contract.
  #
  # @api private
  class WebhookListenerStream
    # Reconnect backoff: doubles from BACKOFF_INITIAL up to BACKOFF_MAX
    # (seconds), and resets after a connection delivered a webhook or stayed
    # up for BACKOFF_MAX.
    BACKOFF_INITIAL = 0.5
    BACKOFF_MAX = 10.0
    # The server sends a heartbeat comment every 15 seconds: a connection
    # silent for this long is dead, and is reopened with Last-Event-ID.
    READ_TIMEOUT = 60

    TRANSPORT_ERRORS = [
      IOError, SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError, Net::HTTPBadResponse
    ].freeze
    private_constant :TRANSPORT_ERRORS

    # An exception the caller's block raised, carried past the transport
    # rescue so it is re-raised as it was, never taken for a dropped stream.
    class CallerError < StandardError
      attr_reader :original

      def initialize(original)
        super(original.message)
        @original = original
      end
    end
    private_constant :CallerError

    # Parses server-sent events from the chunks of one connection. last_id
    # advances only once a frame is complete, so a drop mid-frame
    # re-delivers it.
    class FrameParser
      attr_reader :last_id

      def initialize(last_id)
        @last_id = last_id
        @buffer = String.new(encoding: Encoding::BINARY)
        reset
      end

      # Yields a ListenerEvent per webhook frame and a ListenerClosed for
      # listener_closed; skips comments (heartbeats) and any other event.
      def feed(chunk, &)
        @buffer << chunk.b
        while (newline = @buffer.index("\n"))
          line = @buffer.slice!(0..newline).force_encoding(Encoding::UTF_8).chomp
          line.empty? ? dispatch(&) : field(line)
        end
      end

      private

      def reset
        @event = nil
        @data = []
        @id = nil
      end

      def field(line)
        return if line.start_with?(":")

        name, value = line.split(":", 2)
        value = value.to_s.delete_prefix(" ")
        case name
        when "event" then @event = value
        when "data" then @data << value
        when "id" then @id = value unless value.include?("\0")
        end
      end

      # A frame without its own id line carries the last one (the SSE
      # last-event-ID rule).
      def dispatch
        stream_id = @id || @last_id
        case @event
        when "webhook" then yield webhook_event(stream_id)
        when "listener_closed" then yield listener_closed
        end
        @last_id = stream_id
        reset
      end

      # A frame without a body would be forwarded as an empty POST.
      def webhook_event(stream_id)
        frame = parse_data
        fields = frame.values_at("id", "event_type", "event_id")
        unless fields.all? { |v| v.is_a?(String) && !v.empty? } && frame["body"].is_a?(String)
          raise Manza::Error, "malformed webhook frame #{stream_id.inspect}: missing id, event_type, event_id or body"
        end

        ListenerEvent.new(id: fields[0], event_type: fields[1], event_id: fields[2], body: frame["body"], stream_id: stream_id)
      end

      def listener_closed
        frame = parse_data
        ListenerClosed.new(id: frame["id"], reason: frame["reason"])
      rescue Manza::Error
        ListenerClosed.new(id: nil, reason: nil)
      end

      def parse_data
        parsed = JSON.parse(@data.join("\n"))
        raise Manza::Error, "malformed frame: data is not a JSON object" unless parsed.is_a?(Hash)

        parsed
      rescue JSON::ParserError => e
        raise Manza::Error, "malformed frame: #{e.message}"
      end
    end

    # Net::HTTP's response, shaped like the Faraday one {Manza::Response}
    # wraps, so a refused connect raises the same error classes.
    ErrorResponse = Struct.new(:status, :headers, :body)
    private_constant :ErrorResponse

    def initialize(client, stream_url, last_event_id: nil)
      @client = client
      @stream_url = stream_url
      @last_id = last_event_id
    end

    # Yields ListenerEvent and ListenerClosed values until the stream ends;
    # returns the ListenerClosed. Without a block, an Enumerator.
    def each(&)
      return enum_for(:each) unless block_given?

      uri = target_uri
      backoff = BACKOFF_INITIAL
      opened = false
      loop do
        wait = backoff
        delivered = false
        connected_at = nil
        begin
          on_open = lambda do
            opened = true
            connected_at = monotonic_now
          end
          closed = read_connection(uri, on_open) do |item|
            delivered = true if item.is_a?(ListenerEvent)
            yield item
          end
          return closed if closed

          # Only a healthy connection resets the backoff: one that opens and
          # drops at once is retried more slowly each time.
          backoff = wait = BACKOFF_INITIAL if delivered || monotonic_now - connected_at >= BACKOFF_MAX
        rescue CallerError => e
          raise e.original
        rescue ConnectionError, RateLimitError, ServerError => e
          raise unless opened

          wait = [wait, e.retry_after].max if e.is_a?(RateLimitError) && e.retry_after.to_i.positive?
        end

        sleep(wait)
        backoff = [backoff * 2, BACKOFF_MAX].min
      end
    end

    private

    attr_reader :client

    # One connection. Returns the ListenerClosed that ended the stream, or
    # nil when the connection dropped. Raises a {Manza::Error} for a refused
    # connect and {Manza::ConnectionError} when it never opened.
    def read_connection(uri, on_open)
      streaming = false
      parser = nil
      http(uri).start do |conn|
        conn.request(build_request(uri)) do |response|
          raise_unless_stream!(response)
          streaming = true
          on_open.call
          parser = FrameParser.new(@last_id)
          response.read_body do |chunk|
            parser.feed(chunk) do |item|
              begin
                yield item
              rescue StandardError => e
                raise CallerError, e
              end
              return item if item.is_a?(ListenerClosed)
            end
          end
        end
      end
      nil
    rescue *TRANSPORT_ERRORS => e
      raise ConnectionError, "Stream connection failed: #{e.message}" unless streaming

      nil
    ensure
      @last_id = parser.last_id if parser
    end

    def http(uri)
      Net::HTTP.new(uri.host, uri.port).tap do |http|
        http.use_ssl = uri.scheme == "https"
        http.open_timeout = [client.timeout, 10].min
        http.read_timeout = READ_TIMEOUT
      end
    end

    def build_request(uri)
      Net::HTTP::Get.new(uri).tap do |request|
        request["Authorization"] = "Bearer #{client.api_key}"
        request["User-Agent"] = Client::USER_AGENT
        request["Accept"] = "text/event-stream"
        request["Cache-Control"] = "no-cache"
        # A compressed stream would be buffered by the decoder.
        request["Accept-Encoding"] = "identity"
        request["Manza-Version"] = client.api_version if client.api_version
        request["Last-Event-ID"] = @last_id if @last_id
      end
    end

    # A redirect is never followed (it could carry the key elsewhere): a 3xx
    # raises like any other refusal.
    def raise_unless_stream!(response)
      status = response.code.to_i
      unless status.between?(200, 299)
        headers = response.each_header.to_h
        raise client.build_error(Response.new(ErrorResponse.new(status, headers, parse_json(response.body))))
      end

      media_type = response["content-type"].to_s.split(";").first.to_s.strip.downcase
      return if media_type == "text/event-stream"

      # Not a ConnectionError: a misrouted answer is not retried.
      raise Manza::Error.new("Stream answered #{status} with Content-Type #{response["content-type"].inspect}, " \
                             "not text/event-stream", status: status)
    end

    def parse_json(text)
      JSON.parse(text.to_s)
    rescue JSON::ParserError
      text
    end

    # The stream_url, relative or absolute, resolved against the client's
    # base URL. Any other scheme, host or port is refused: the API key is
    # never sent elsewhere.
    def target_uri
      raise Manza::ArgumentError, "webhook listener has no stream_url" if @stream_url.to_s.empty?

      ref = parse_uri(@stream_url, "webhook listener stream_url")
      return parse_uri("#{client.base_url}/#{@stream_url.sub(%r{\A/+}, "")}", "stream_url") if ref.relative?

      base = parse_uri(client.base_url, "base URL")
      return ref if origin(ref) == origin(base)

      # The path carries the signed stream token: leave it out.
      raise Manza::ArgumentError, "webhook listener stream_url #{ref.scheme}://#{ref.host} is not on the API host #{base.host}"
    end

    def parse_uri(text, what)
      URI.parse(text)
    rescue URI::InvalidURIError
      raise Manza::ArgumentError, "#{what} is not a URL"
    end

    def origin(uri)
      [uri.scheme.to_s.downcase, uri.host.to_s.downcase, uri.port]
    end

    def monotonic_now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end

# frozen_string_literal: true

module Manza
  module Resources
    # Listen sessions (beta): a copy of the entity's webhook events (and,
    # with `authorizer: true`, its transfer-authorization challenges)
    # streamed to a local tool over server-sent events, with no public
    # endpoint. The server sends bodies unsigned: sign each one when you
    # forward it, with the session's `signing_secret` ({Manza::Webhook.sign}).
    #
    #   listener = manza.webhook_listeners.create(events: ["payment_link.paid"]).body
    #   manza.webhook_listeners.stream(listener) do |event|
    #     next unless event.is_a?(Manza::ListenerEvent)
    #
    #     # POST event.body to the local server, signed with listener["signing_secret"]
    #   end
    #   manza.webhook_listeners.close(listener["id"])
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
      # secret, the same on every session of that key. An unknown event or
      # a tenth open session raises {Manza::ValidationError} (`param`
      # "events"), more than 10 creates a minute {Manza::RateLimitError}, and
      # a missing scope {Manza::ForbiddenError} (`insufficient_scope`).
      def create(events: [], authorizer: false)
        http_post("api/webhook_listeners", body: { events: Array(events), authorizer: authorizer })
      end

      # DELETE /api/webhook_listeners/:id
      #
      # Closes the session (204); an open stream gets a final
      # `listener_closed` frame. Another key's session raises
      # {Manza::NotFoundError}.
      def close(id)
        http_delete(encode_path("api/webhook_listeners", id))
      end

      # GET {stream_url}: reads the session's server-sent event stream and
      # yields a {Manza::ListenerEvent} per webhook (its `body` the exact
      # JSON text to forward), then a {Manza::ListenerClosed} when the
      # session is closed, revoked or its key changed, which ends the stream
      # and is returned. Without a block, returns an Enumerator.
      #
      # `listener`: the create response (body Hash or {Manza::Response}), or
      # its `stream_url`. `last_event_id`: resume after a
      # {Manza::ListenerEvent#stream_id} seen earlier (the server keeps about
      # 5 minutes of frames).
      #
      # A dropped connection is reopened with `Last-Event-ID`, backing off
      # from 0.5s to 10s (at least a 429's `Retry-After`), so no frame the
      # server still keeps is lost or repeated. Raises, ending the stream:
      # - the {Manza::Error} subclass for the status of a refused connect:
      #   {Manza::ForbiddenError} for a 403 (how the API refuses a connect,
      #   a reconnect to an expired or closed session included: create a new
      #   one), {Manza::NotFoundError} for a 404, {Manza::AuthenticationError}
      #   for a 401, and on the first connect also {Manza::RateLimitError}
      #   (429) or {Manza::ServerError} (5xx); a 3xx (never followed) raises
      #   a plain {Manza::Error};
      # - {Manza::ConnectionError} when the first connect fails;
      # - {Manza::Error} for a 2xx that is not `text/event-stream`, a webhook
      #   frame without a non-empty `id`, `event_type`, `event_id` and `body`,
      #   or a `listener_closed` frame whose data is not a JSON object;
      # - {Manza::ArgumentError} when `stream_url` is blank or has no path.
      # The stream is always read on the client's base URL: an absolute
      # `stream_url` gives only its path and query, so the API key never
      # leaves the API host (staging answers with a legacy host).
      # A 429, a 5xx or a transport error after the stream first opened is
      # retried. An exception from the block propagates as it is.
      def stream(listener, last_event_id: nil, &)
        WebhookListenerStream.new(client, stream_url_of(listener), last_event_id: last_event_id).each(&)
      end

      private

      def stream_url_of(listener)
        listener = listener.body if listener.is_a?(Response)
        return listener["stream_url"] || listener[:stream_url] if listener.is_a?(Hash)

        listener
      end
    end
  end
end

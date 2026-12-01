# Changelog

All notable changes to `manza` (formerly `zazu-ruby`) are documented here.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
This project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [2.1.0] - 2026-12-01

Synced to the Manza API at getmanza/app `f9c74dc9df` (API version still
`2026-11-13`, no request migrations). Additive: no SDK signature changed.

### Added

- `manza.webhook_deliveries`: `list(endpoint_id, status:, limit:, cursor:)`
  (`GET /api/webhook_endpoints/:id/deliveries`; `status` failed, pending or
  succeeded, any other a 400 `Manza::ValidationError` with `param` `status`),
  `get(id)` (adds `payload` and `response_body`) and `retry(id)` (202
  `{delivery_id, status: "queued"}`; a delivery that has not failed, a
  disabled endpoint or a closed transfer challenge raises a 422
  `Manza::ValidationError`, `type` `state_error`).
- `manza.webhook_endpoints.retry_failed(id)`: queues the endpoint's failed
  deliveries of the last 7 days (at most 500), 202 `{status: "queued", count}`.
- **Beta:** listen sessions. `manza.webhook_listeners.create(events:,
  authorizer:)` (201 `{id, events, authorizer, expires_at, stream_url,
  signing_secret}`), `close(id)` (`DELETE`), and `stream(listener,
  last_event_id:)`, which reads the session's server-sent event stream over
  `Net::HTTP` and yields a `Manza::ListenerEvent` (`id`, `event_type`,
  `event_id`, `body` as the exact JSON text, `stream_id`) per `webhook` frame,
  then a `Manza::ListenerClosed` (`id`, `reason`) that ends the stream and is
  returned. A dropped connection is reopened with `Last-Event-ID` (backoff
  0.5s to 10s, at least a 429's `Retry-After`); a refused connect, a first
  connect that fails, a non-event-stream answer or a malformed frame (a
  `webhook` frame missing a non-empty `id`, `event_type`, `event_id` or `body`,
  or a `listener_closed` frame whose data is not JSON) raises.
  The stream is read on the client's base URL: an absolute `stream_url`
  gives only its path and query, so the API key never leaves the API host.
  Needs the new API key scope `webhook_listeners:write`
  (`Manza::Resources::WebhookListeners::SCOPE`). Mirrors manza-go 2.0.1's
  `WebhookListeners`, with these differences: Go ends silently on
  `listener_closed` where Ruby yields and returns it; Go refuses a
  `stream_url` whose host differs from the base URL's, where Ruby keeps the
  base host (staging answers `stream_url` on `staging.zazu.ma` to a client on
  `ma.manza.dev`, which Go's rule refuses); Ruby also rejects a webhook frame
  with an empty `body` and a `listener_closed` frame whose data is not JSON,
  which Go accepts.
- `Manza::EntityRestrictedError`, a `Manza::ForbiddenError` raised for a 403
  whose `type` is `entity_restricted`: staff keep the entity read-only and
  every endpoint refuses until they lift it.
- `Manza::WebhookEvents` constants for the reversal events:
  `payment_link.refunded`, `payment_link.charged_back`,
  `payment_link.dispute_opened`, `checkout_session.refunded`,
  `checkout_session.charged_back` and `checkout_session.dispute_opened`
  (`dispute_opened` South Africa only; each is sent only to an endpoint
  subscribed to it by name). `Manza::Reversal` names the known `kind`
  (`refund`, `chargeback`), `status` (`pending`, `completed`, `cancelled`)
  and `resolution` (`won`) values; all three stay open strings.
- Documented: `reversed_amount` (a decimal string) on payment links and
  checkout sessions, and `transaction.reversals` on checkout sessions; the
  SDK passes them through unchanged.

### Server behaviour

The API changed these without a wire-shape change; the SDK is unchanged.

- `invoices.send_invoice` on an invoice without a usable `send_to_email`
  raises a 422 `Manza::ValidationError` with `param` `send_to_email` and
  leaves the invoice as it was (it used to be marked `sent`). An `overdue`
  invoice can be sent: it stays `overdue` and gets `sent_at`.
- `invoices.create` (and `credit_note`) with a key holding
  `invoices:auto_approve` and no `send_to_email` answers `status: approved`
  with `sent_at: nil` (it used to answer `sent`).
- `invoices.mark_as_paid` takes an unsent `approved` invoice.
- Credit notes: `due_date` is always nil (an update that sets one is a 422),
  `status` is one of draft, pending_approval, declined, approved, sent or
  cancelled, `mark_as_paid` raises a 422 `state_error`, and cancelling one in
  `pending_approval` raises a 422 `state_error`.
- An invoice `reference` over 64 characters raises a 422
  `Manza::ValidationError` with `param` `reference`.
- A South African sole trader without a CIPC number can invoice.
- Transactions: `source_type` may be `bill_payment` (Morocco), and
  `transaction_type` may be `Bill Payment`, `Mobile Top-up`, `Card Payment
  Refund`, `Card Payment Reversed` or `Card Payment Reversal Undone`.
- The 403s "API access not enabled" and "Feature not enabled" for the API,
  webhooks, payment links and invoicing are gone, as is the flag that gated
  `transfer_method` `instant` in Morocco: `instant` is now always accepted
  there (`standard` still is too). The `ip_not_allowed` 403 has a new message.

### Changed (cassettes)

Every cassette is re-recorded against staging. New cassettes, and changed
requests, an SDK replaying `cassettes-v2.1.0` sends:

| Cassette | Request |
|---|---|
| `invoices/create` | `POST https://ma.manza.dev/api/invoices` with new dates (`issue_date` `2026-12-01`, `due_date` `2026-12-31`) |
| `webhook_deliveries/list` | `GET https://ma.manza.dev/api/webhook_endpoints/fixture-webhook-id/deliveries?limit=10` |
| `webhook_deliveries/list_invalid_status` | `GET https://ma.manza.dev/api/webhook_endpoints/fixture-webhook-id/deliveries?limit=100&status=bounced`: 400, `param` `status` |
| `webhook_deliveries/get` | `GET https://ma.manza.dev/api/webhook_deliveries/fixture-webhook-delivery-id` |
| `webhook_deliveries/retry_not_failed` | `POST https://ma.manza.dev/api/webhook_deliveries/fixture-webhook-delivery-id/retry`: 422 `state_error` (a delivery fails only after ~28h of retries, so the 202 cannot be recorded) |
| `webhook_endpoints/retry_failed` | `POST https://ma.manza.dev/api/webhook_endpoints/fixture-webhook-id/retry_failed`: 202 |
| `webhook_endpoints/retry_failed_disabled` | `POST https://ma.manza.dev/api/webhook_endpoints/fixture-disabled-webhook-id/retry_failed`: 422 `state_error` |
| `webhook_listeners/create` | `POST https://ma.manza.dev/api/webhook_listeners` `{"events":["payment_link.paid"],"authorizer":false}`: 201 (`stream_url` ends in `<STREAM_TOKEN>`, `signing_secret` is `<WEBHOOK_SIGNING_SECRET>`), then the `DELETE` closing it |
| `webhook_listeners/close` | `POST https://ma.manza.dev/api/webhook_listeners` `{"events":[],"authorizer":false}`, then `DELETE https://ma.manza.dev/api/webhook_listeners/<id>`: 204 |
| `invoices/create_long_reference` | `POST https://ma.manza.dev/api/invoices` with a 65-character `reference`: 422, `param` `reference` |

The stream itself has no cassette (VCR cannot record server-sent events):
`spec/manza/webhook_listener_stream_spec.rb` specs it against a local socket.

## [2.0.0] - 2026-11-14

Synced to the Manza API at getmanza/app `906ec486e5` (API version
`2026-11-13`). A major release: see Migrating from 1.x below.

### Removed

- **Breaking:** `manza.invoices.create_payment_link` (`POST
  /api/invoices/:id/payment_link`). The API retired the endpoint: ask for the
  link with `generate_payment_link: true` on `invoices.create` or
  `invoices.update` instead.
- **Breaking:** the v1 transfer-authorization signer. `Manza::TransferAuthorization`
  builds only the v2 input (below).

### Changed

- **Breaking:** `Manza::TransferAuthorization::SIGNATURE_VERSION` is
  `manza.transfer-authorization.v2`, and `signature_input` takes a required
  `transfer_method:` keyword, appended after `client_reference` (`""` when
  nil): `manza.transfer-authorization.v2|payment_id|nonce|amount|currency_code|account_id|payee|client_reference|transfer_method`.
  The API verifies v2 for every request that is unpinned or sends
  `Manza-Version: 2026-11-13`; only `2026-03-27` still verifies v1. Pass the
  payment's `transfer_method` as the API returned it.
- The example authorizer (`examples/transfer_authorizer`) records the
  create response's `transfer_method` in its ledger, checks it against the
  webhook's `payment.transfer_method`, signs v2, and compares its input with
  the webhook's `signature_input_v2`. `Ledger#record` takes `transfer_method:`.
- Invoice docs: `account_id` is required on `invoices.create` (without one
  the API answers 422 `state_error`; an account that is not the entity's,
  422 with `param` `account_id`), and `invoices.update` takes it too. An
  invoice's `status` may be `declined`, and `invoices.delete` also takes a
  `declined` invoice that has no number.

### Added

- `Manza::PlanLimitReachedError`, a `Manza::ValidationError` raised for a
  422 whose `type` is `plan_limit_reached` (a plan cap, which the API used
  to answer with a 500). `#kind`, `#current` and `#max` read the cap from
  the error body; `#to_h` includes them.
- `generate_payment_link` on `invoices.create` and `invoices.update` (needs
  the `payment_links:write` scope; taken only while payment links are
  enabled for the entity). Invoice responses carry `generate_payment_link`
  and the embedded `account`.
- `transfer_method` on `payments.create`: `eft` or `rtc` in South Africa,
  `standard` or `instant` in Morocco; one the market does not offer raises
  `Manza::ValidationError` with `param` `transfer_method`. Payment responses
  carry `transfer_method` (the rail sent, the provider's default when left
  out, nil where the market offers no choice).
- Documented: the authorization `refusal_reason` `rail_limit_exceeded`
  (status `superseded`): an authorized transfer over its rail's limit at
  execution, sent to the approvers; the authorize call raises a 422
  `Manza::ValidationError` (`state_error`). A non-boolean
  `generate_payment_link` raises `Manza::ValidationError` (400).
- Documented: the `payment.authorization_requested` webhook's
  `signature_input_v2` and `payment.transfer_method`, and
  `transfer_authorizer.get`'s `trust_new_payees` and `new_payee_limit`.

### Fixed (API side, no wire change)

- `accounts.list_transactions` and `accounts.get_transaction` return
  posted movements only (getmanza/app 818432457a); the SDK is unchanged.

### Changed (cassettes)

Every cassette was re-recorded against staging. An SDK that replays
`cassettes-v2.0.0` sends these changed or new requests:

| Cassette | Request |
|---|---|
| `invoices/create` | `POST https://ma.manza.dev/api/invoices` with `account_id` (`fixture-account-id`), `generate_payment_link: true` and new dates (`issue_date` `2026-11-14`, `due_date` `2026-12-14`: staging refuses a date in a month before its newest invoice number) |
| `invoices/create_invalid_generate_payment_link` (new) | `POST https://ma.manza.dev/api/invoices` with `generate_payment_link: "yes please"`: 400 |
| `invoices/create_without_account` (new) | `POST https://ma.manza.dev/api/invoices` without `account_id`: 422 `state_error` |
| `invoices/update` | `PATCH https://ma.manza.dev/api/invoices/fixture-invoice-id` with `account_id`, `notes` and `generate_payment_link: true` |
| `payments/create` | `POST https://ma.manza.dev/api/payments` with `transfer_method: "standard"` |
| `payments/create_invalid_transfer_method` (new) | `POST https://ma.manza.dev/api/payments` with an unoffered `transfer_method`: 422, `param` `transfer_method` |

The authorize cassettes sign v2 over `transfer_method` `standard` (the
seeded drafts send it); the recorded `signature` stays scrubbed to
`<SIGNATURE>`, and replay matches the body without it. The
`invoices/create_payment_link` cassette never existed (the spec was
pending).

### Migrating from 1.x

- **`create_payment_link` is gone.** Replace
  `manza.invoices.create_payment_link(id, account_id: acc)` with
  `manza.invoices.update(id, account_id: acc, generate_payment_link: true)`,
  or pass `generate_payment_link: true` on create. `update` returns the
  invoice, not a link: the link is made from the invoice's account when
  the invoice is approved, and appears in the invoice's `payment_link`.
  `update` takes only an invoice that is still `draft`,
  `pending_approval` or `declined` (any other raises
  `Manza::ValidationError`, `state_error`); for an invoice already
  approved or sent, there is no API path to attach a link to it:
  `manza.payment_links.create(account_id:, amount:, ...)` makes a
  standalone link instead.
- **`account_id` is required on invoice create.** Pass the account the
  invoice is paid into (`manza.accounts.list`); 1.x calls without it now
  raise `Manza::ValidationError`.
- **v2 signatures only.** Add `transfer_method: payment["transfer_method"]`
  to every `Manza::TransferAuthorization.signature_input` call, and compare
  with the webhook's `signature_input_v2` instead of `signature_input`. A
  client pinned to `Manza-Version: 2026-03-27` (`api_version:` or
  `MANZA_API_VERSION`) is verified v1 and must stay on manza 1.x; unpin it,
  or pin `2026-11-13`, to move to 2.0.
- **Plan caps.** A `rescue Manza::ServerError` around creates that may hit
  a plan cap no longer catches it: rescue `Manza::PlanLimitReachedError`
  (or its parent `Manza::ValidationError`), and do not retry it.

## [1.3.0]

### Added

- `manza.payments` (`Manza::Resources::Payments`): `create`, `get`,
  `authorize` and `decline` on the API's canonical paths, `POST
  /api/payments`, `GET /api/payments/:id`, `POST /api/payments/:id/authorize`
  and `POST /api/payments/:id/decline`. The API renamed transfer drafts to
  payments; request and response bodies are unchanged, and so is the
  `Manza::TransferAuthorization` signature input.

### Deprecated

- `manza.transfer_drafts` and `Manza::Resources::TransferDrafts`. Both keep
  working for all of 1.x: the accessor returns `manza.payments` and the
  constant names the same class, so the old name now calls `/api/payments`
  too. They warn only when Ruby's deprecation warnings are on
  (`Warning[:deprecated] = true` or `ruby -W:deprecated`). The server keeps
  `/api/transfer_drafts` as a permanent alias.

### Changed (cassettes)

The nine payment cassettes moved from `transfer_drafts/` to `payments/`
and match a new URI. An SDK that replays `cassettes-v1.3.0` sends:

| Cassette | Request |
|---|---|
| `payments/create` | `POST https://ma.manza.dev/api/payments` |
| `payments/create_duplicate` | `POST https://ma.manza.dev/api/payments` |
| `payments/get` | `GET https://ma.manza.dev/api/payments/fixture-transfer-draft-id` |
| `payments/get_refused` | `GET https://ma.manza.dev/api/payments/fixture-refused-draft-id` |
| `payments/authorize` | `POST https://ma.manza.dev/api/payments/fixture-authorizable-draft-id/authorize` |
| `payments/authorize_bad_signature` | `POST https://ma.manza.dev/api/payments/fixture-bad-signature-draft-id/authorize` |
| `payments/authorize_same_key` | `POST https://ma.manza.dev/api/payments/fixture-authorizable-draft-id/authorize` |
| `payments/authorize_new_payee` | `POST https://ma.manza.dev/api/payments/fixture-new-payee-draft-id/authorize` |
| `payments/decline` | `POST https://ma.manza.dev/api/payments/fixture-declinable-draft-id/decline` |

Each was `/api/transfer_drafts…` with the same rest of the path, under
`transfer_drafts/<name>`. The fixture placeholders keep their names
(`fixture-transfer-draft-id`, …). Every other cassette was re-recorded with
the same method, URI and request body as in `cassettes-v1.2.0`, and every
response keeps its status and the same JSON keys.

## [1.2.0]

1.1.0 was never published: its changes (the webhook verifier and the
example) ship here.

### Added

- `manza.transfer_authorizer.get` (`GET /api/transfer_authorizer`): the
  enrolled authorizer's `status`, `suspension_reason`, limits,
  `daily_authorized_total`, `secret_expires_at` and `webhook_endpoint_id`.
  Raises `Manza::NotFoundError` when none is enrolled.
- Documented the new pass-through fields: a draft's `authorization` carries
  `refusal_reason` (status `refused` when it went to the approvers at
  create time), bank accounts carry `trusted`, and the challenge webhook's
  `payment.payee_trusted` says whether the payee was trusted already.
- `examples/transfer_authorizer/`: `preflight.rb` checks every setup step
  and prints the fix; `create_transfer.rb` prints the authorization status
  and refusal reason in words; the authorizer logs a new payee, declines it
  with `ALLOW_NEW_PAYEES=false`, and retries 409 `authorization_busy`.
- README: setup step 6 is "Approve transfers to new payees" (or trust each
  payee), step 7 the preflight.
- Cassettes re-recorded against `ma.manza.dev`, with new ones for
  `transfer_authorizer/get`, a refused draft, a new-payee authorize and the
  payee trusted afterwards.
- `Manza::Webhook` verifies incoming webhook deliveries: `verify?` (boolean),
  `construct_event` (returns the parsed event, raises `Manza::ArgumentError`)
  and `sign`. Reads `X-Manza-*` headers in any case, the Rack `HTTP_X_MANZA_*`
  form and the legacy `X-Zazu-*` names; checks the timestamp within 5 minutes
  (`tolerance: nil` skips it, for local replay only). The spec carries a fixed test vector every SDK
  reuses.
- `examples/transfer_authorizer/`: a runnable two-key transfer authorizer
  (Rack app plus a creator script and a JSON ledger). Not shipped in the gem.
- README: "Setup, step by step" for machine-authorized transfers.

### Changed (cassettes)

Two existing cassettes match a different request body. An SDK that replays
`cassettes-v1.2.0` sends these exact bodies:

- `transfer_drafts/create`: `amount` `"10.00"`, the staging per-transfer
  limit (the old `"150.00"` exceeds it and was refused), and a new `internal_notes`
  `"[zazu-ruby-fixture] create spec - do not approve"`. The response's
  `authorization` is a `pending` challenge.
- `beneficiaries/create`: `company_name` `"Manza Fixture Beneficiary spec"`
  (staging now accepts only unaccented letters, digits and spaces).

Responses are scrubbed further: account `balance` and transaction
`account_balance_after` read the synthetic decimal `"1000.0"`, and the
authorizer's `daily_authorized_total` reads `"0.0"`, in every cassette.

## [1.0.0]

The SDK is renamed from Zazu to Manza and released as `manza` 1.0.0.
The API surface is otherwise unchanged.

### Migration from `zazu-ruby` 0.x

| Was | Now |
|---|---|
| `gem "zazu-ruby"` | `gem "manza"` |
| `require "zazu"` | `require "manza"` |
| `Zazu.new`, `Zazu::Client`, `Zazu::Error`, … | `Manza.new`, `Manza::Client`, `Manza::Error`, … |
| `ZAZU_API_KEY` | `MANZA_API_KEY` |
| `ZAZU_BASE_URL` | `MANZA_BASE_URL` |
| `ZAZU_API_VERSION` | `MANZA_API_VERSION` |
| `ZAZU_TIMEOUT` | `MANZA_TIMEOUT` |
| `Zazu-Version` request header | `Manza-Version` |
| User-Agent `zazu-ruby/x` | `manza-ruby/x` |

The `ZAZU_*` environment variables keep working for all of 1.x: when
the `MANZA_*` one is unset, the client reads the old name and prints a
one-time deprecation warning per variable.

### Changed

- Gem `zazu-ruby` → `manza`, namespace `Zazu` → `Manza`, repository
  `getmanza/zazu-ruby` → `getmanza/manza-ruby`.
- Requests send `Manza-Version` and User-Agent `manza-ruby/<version>`.
- `Response#api_version` reads `Manza-Version`, falling back to
  `Zazu-Version`.
- Cassettes use the placeholders `<MANZA_API_KEY>` and `<MANZA_VERSION>`
  (were `<ZAZU_API_KEY>`, `<ZAZU_VERSION>`). Other SDKs replaying them
  must rename their placeholders in lockstep.
- Fixture and staging env vars for recording are `MANZA_FIXTURE_*` and
  `MANZA_STAGING_*`, with no fallback. Rename them in your `.env`.

## [0.3.1]

Final release under the old `zazu-ruby` name, published from the
`zazu-legacy` branch.

### Deprecated

- `require "zazu"` prints a deprecation warning, and the gem shows a
  post-install message pointing to `gem "manza"`.

## [0.3.0]

### Added

- `Zazu::ConflictError` (409), the 10th error class. A duplicate
  `client_reference` on a transfer draft raises it with `#payment_id`
  naming the existing draft. 400 now maps to `Zazu::ValidationError`
  (lists return 400 for a malformed `limit`/`cursor`).
- `TransferDrafts#authorize(id, authorization_id:, signature:)` and
  `#decline(id, authorization_id:, reason: nil)` for machine-authorized
  transfers. A blank signature raises `Zazu::ArgumentError` locally —
  the API would count it as a failed attempt.
- `TransferDrafts#create` documents the new optional `client_reference`;
  responses carry `client_reference` and `authorization`.
- `Zazu::TransferAuthorization` — `signature_input`, `sign` and
  `payee_for`, the HMAC-SHA256 signer for authorization challenges, with
  a fixed test vector shared across SDKs
  (`spec/zazu/transfer_authorization_spec.rb`).
- `Beneficiaries#create`, `#list_external_accounts`,
  `#get_external_account` and `#create_external_account`.
- `Zazu::Resources::PayeeTrustRequests` (`zazu.payee_trust_requests`) —
  `create(external_account_ids:)` and `get(id)`.
- Docs for new pass-through fields: checkout session `customer_name`,
  `collect_billing_address`, `billing_address`, `settled_at`,
  `transaction` and the `clearing` status; payment link billing fields;
  customer `registration_number` / `vat_number` (and MA-only `tax_id` /
  `ice_number`).

### Changed

- Default base URL is now `https://ma.manza.finance` (Morocco production;
  South Africa is `https://za.manza.finance`). Cassettes are recorded
  against staging at `https://ma.manza.dev`. The old `zazu.ma` hosts are
  still served.
- Cassettes scrub `Manza-Version`, `account_number`, `bank_identifier`
  and the authorize request `signature`. The three authorize cassettes
  match the request body minus `signature` (`body_without_signature`),
  which replay cannot reproduce; other SDKs should do the same.
- `rake fixtures:seed` needs a second, authorizer API key, the
  authorizer endpoint's signing secret and a tunnel to a local webhook
  receiver (see the one-time setup in `lib/tasks/fixtures.rake`).
  Re-recording now executes a real 10.00 MAD transfer (the API minimum).
- Every cassette is re-recorded against `ma.manza.dev`, including the
  full machine-authorization path (authorize 200, decline 200, bad
  signature 422, same key 403, duplicate client_reference 409).

## [0.2.1]

### Added

- `Zazu::Resources::TransferDrafts` — `create` and `get`. Creating a
  draft routes it into the workspace's in-app approval flow; the API
  never executes a transfer itself. Lifecycle: `requested` →
  `processing` → `completed` / `failed`.
- `Zazu::Resources::Beneficiaries` — `list` and `get`, the read-only
  recipient directory (each beneficiary embeds its bank accounts;
  the `default` one is used when a transfer names only the
  beneficiary_id).
- Fixture seeding: `discover_beneficiary_id!` + `seed_transfer_draft!`.
  The transfer_drafts/beneficiaries cassettes in this release are
  hand-authored against the documented contract; re-record via
  `rake fixtures:record` once the endpoints are live on staging.

## [0.2.0]

### Added

- `Zazu::Resources::CheckoutSessions` — `create` and `get` for one-off
  hosted checkout sessions. Status enum: `open`, `processing`,
  `complete`, `expired` (read-only — no API to mutate). No list, no
  update, no delete; sessions are addressed by their `cs_…` id.

## [0.1.0]

Initial release.

### Added

- `Zazu::Client` — Faraday + HTTPX adapter, JSON request/response, retry middleware.
- Resource modules: `Accounts`, `Customers`, `Entity`, `Invoices`, `PaymentLinks`, `WebhookEndpoints`.
- Cursor-based pagination via `Zazu::Page` (max 100 records per page; no auto-pagination).
- Error hierarchy: `AuthenticationError`, `ForbiddenError`, `NotFoundError`,
  `ValidationError`, `RateLimitError`, `ServerError`, `ConnectionError`,
  `ConfigurationError`, `ArgumentError` — all under `Zazu::Error`.
- VCR-backed RSpec suite covering every public method.
- Cassette tarball published as a release asset for cross-language SDK reuse.

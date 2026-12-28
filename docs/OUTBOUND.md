# Outbound messages and booking verification

The optional Python 3.10+ client runs from the repository root and uses only the standard library. It claims **one** eligible message per invocation. Each command can contact a real recipient when enabled. Leave it disabled in demos. Run the isolated tests with `python -B -m unittest discover -s tests -p test_outbound.py`.

## Configure a private service account

Use a secret manager to inject the following environment variables. Keep credentials out of command arguments, source control and logs. Use separate credentials for each provider and deployment. The public listener blocks internal routes. Give the adapter a private HTTPS route to the Rust API, with a trusted server certificate. Never publish this route.

| Variable | Meaning |
| --- | --- |
| `VET_OUTBOUND_ENABLED` | Set to `yes` only for a configured worker |
| `VET_DISPATCH_ORIGIN` | Private API HTTPS origin without a path |
| `VET_DISPATCH_KEY` | Bearer secret shared with the API, 32 or more printable ASCII characters without spaces |
| `VET_DISPATCH_TENANT`, `VET_DISPATCH_BRANCH` | UUIDs matching the server deployment. The server pins scope. The client separates its journals by these identifiers and checks the booking code tenant. |
| `VET_OUTBOUND_DIR` | Existing absolute directory for private state, defaulting to the repository root |
| `VET_SMTP_HOST`, `VET_SMTP_PORT` | Relay hostname and STARTTLS port, default 587 |
| `VET_SMTP_USERNAME`, `VET_SMTP_PASSWORD`, `VET_SMTP_FROM` | Authenticated relay account, password and single sender address |
| `VET_PUBLIC_ORIGIN` | Owner-facing HTTPS origin for booking verification only |
| `VET_SMS_URL`, `VET_SMS_KEY` | HTTPS provider endpoint and independent bearer secret for SMS |
| `VET_WHATSAPP_URL`, `VET_WHATSAPP_KEY` | Equivalent settings for WhatsApp |

Only configure the channels in use. Provider URLs must use a different host from the API and have no user information, query or fragment. The client disables HTTP proxies and redirects. Network operations use 15-second socket timeouts. The private journal lives under `<VET_OUTBOUND_DIR>/.local/dispatch/dispatch-<tenant>-<branch>.sqlite3`. On Windows, restrict the parent directory ACL to the worker account before use. On POSIX the journal directory and file must be owner-only. Keep this state persistent and private across restarts.

## Process a message

Run one command at a time for a given deployment. Schedule only the required channels. A successful process prints the recorded action or `empty`. Check for failed outcomes even with exit code 0. Exit code 1 calls for operator review.

- `python -m bridge.outbound Booking` requests a fresh code from `takeBooking` and sends the private URL `<VET_PUBLIC_ORIGIN>/today#clinic=<code>` by email. The client reports `bookingSent` or `bookingFailed` and rejects expired links. Disable link tracking and rewriting at the relay.
- `python -m bridge.outbound Email` requests a queued message. Both email paths require certificate-verified STARTTLS before login. The relay's acceptance of the message counts as `delivered`. Inbox delivery and later bounces remain outside this integration. Permanent recipient or message rejection counts as `failed`.
- `python -m bridge.outbound SMS` or `python -m bridge.outbound WhatsApp` requires an international phone number starting with `+` followed by 8–15 digits. The provider must implement the contract below or use a compatible gateway.

The client posts JSON with a provider-specific bearer token and an `Idempotency-Key` equal to the opaque UUID in the request. No clinic credentials or booking codes are forwarded.

```json
{"id":"3fd3bc84-3d28-41ae-ad00-46cd1209d309","channel":"SMS","recipient":"+12025550102","body":"Your reminder"}
```

Return HTTP 200, `application/json`, the exact same ID, a final state of `delivered` or `failed`, and an opaque provider reference. References must contain 2–120 ASCII letters, digits or characters from `_./:-`. Never include contact details, message text or secrets in a reference.

```json
{"id":"3fd3bc84-3d28-41ae-ad00-46cd1209d309","state":"delivered","reference":"receipt-4711"}
```

## Resolve an uncertain delivery

Timeouts, a queued or mismatched response, or an interrupted process leave the lease unresolved. The client never automatically resends it. Stop the worker and inspect the private journal with a local SQLite client.

```sql
SELECT key, channel, created, outcome, reference FROM journal WHERE acknowledged=0;
```

The key is the mobile provider ID or the part of the SMTP Message-ID before `@`. If the outcome is blank, confirm the result with the provider before recording anything. If an outcome was recorded before an acknowledgement failed, reuse the exact saved outcome and reference. Supply a single JSON object through standard input to `python -m bridge.outbound reconcile`. Use the journal key as `id` and the same result format shown above, including for booking emails. This submits only the acknowledgement to the clinic API. A conflicting outcome or reference is rejected.

If no journal row exists after a lost claim response, investigate the server's branch audit records before any further action. Never guess a result, requeue an uncertain delivery or copy private codes into logs. A booking owner can submit a new request after expiry.

# Hosted payment links

A trusted terminal adapter can offer a checkout link for the owner’s current invoice balance. The owner pays on the provider’s HTTPS site. The clinic records a card receipt only after the adapter verifies capture and sends an authenticated final result.

## Staff workflow

1. Verify the owner, issue a patient portal for the animal and confirm that the invoice appears there. A booking link alone does not grant access to billing.
2. In the invoice branch, billing staff or an administrator queue the owner balance using **Card terminal**. This reserves the balance against competing collections. The adapter chooses one payment channel per request.
3. Once the adapter attaches its link, the owner refreshes that patient’s portal and opens the payment link on the invoice. The provider collects payment details directly.
4. Check the receipt in the clinic after the provider confirms capture. If the link expires or a payment result is uncertain, reconcile the provider transaction before attempting another collection.

## Configure the private adapter

Use the [terminal adapter](CHECKOUT_V2.md) configuration for the intended tenant and branch. Set `VET_CHECKOUT_ORIGIN` on the API to the provider’s exact lowercase HTTPS origin, for example `https://pay.example.com`. Use a DNS hostname without credentials, port, trailing slash, path, query or fragment. Use a dedicated trusted checkout host with no untrusted redirects. The server injects this origin. A callback cannot select its own host. Unconfigured deployments can continue using the ordinary terminal protocol.

All calls below are authenticated JSON requests to `POST /api/internal/terminal` over a private encrypted connection. Set `Authorization: Bearer <VET_TERMINAL_KEY>`. Never include tenant, branch, actor, portal codes, card numbers, PINs or security codes in callback payloads. Keep leases, checkout URLs and provider credentials out of access logs.

### Attach one hosted session

Take the intent with `{"action":"take"}`. Persist the returned `intent`, `lease`, `amountMinor` and `currency` securely. Use the intent as the provider’s idempotency key when creating a single-use checkout for the exact amount in minor units. Disable any parallel physical terminal charge for that intent.

Send these four fields back unchanged, along with the provider URL. The following request uses fictional data.

```json
{
  "action": "hosted",
  "intent": "01234567-89ab-4def-8123-456789abcdef",
  "lease": "12345678-9abc-4def-8123-456789abcdef",
  "amountMinor": 12000,
  "currency": "INR",
  "url": "https://pay.example.com/checkout/example-token"
}
```

The URL must start with the configured origin followed by a slash and a nonempty path. The API accepts a limited ASCII URL syntax up to 2,048 characters. It rejects credentials, whitespace, backslashes, fragments, other hosts and protocol-relative paths. It never fetches this URL.

Success returns `state` equal to `hosted`, the `intent` and an `expires` timestamp. The portal shows `paymentUrl` for at most 30 minutes or until the portal expires, whichever comes first. Retrying the same attachment returns its original expiry. Replacing the URL or binding the intent to a newly issued portal is rejected.

### Confirm the outcome

Verify the transaction with the provider. Send the same intent, lease, amount and currency with a unique provider `reference` and the terminal action `captured` for a confirmed payment or `declined` for confirmed non-payment. See [Checkout and card terminals](CHECKOUT_V2.md) for the exact final payload. Browser redirects and page visits cannot settle an invoice.

A terminal result removes the link. The API also clears it when staff revoke or replace portal access. Expired rows are excluded from portal reads and cleaned up on the next successful attachment for the tenant. Every display rechecks the original portal, patient, owner, branch, authorised staff, invoice version, currency and outstanding amount. The durable event history retains the intent and expiry without the provider URL.

A previously opened provider page can outlive a portal session. Enforce session expiry and cancellation at the provider too. Link expiry does not release a payment reservation or prove that no funds moved. If a result is lost, check the provider and replay only its verified outcome. A final capture reporting a changed invoice requires manual review.

The SQL journey suite exercises attachment validation, replay conflicts, patient isolation, expiration, portal replacement and capture cleanup with fictional data. A live adapter and provider credentials are deployment requirements.

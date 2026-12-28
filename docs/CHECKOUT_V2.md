# Checkout and card terminals

Billing staff and administrators work in the selected branch. Use the normal consolidated checkout to invoice a patient. Each service retains its source and clinician. The selected veterinarian covers lines with no assigned clinician. Review the recalculated total before posting.

- **Walk-in sale** lists active retail mappings with a price and available whole units. Pick stock out of bins first. Expired, held and fully reserved lots cannot be sold. Review the cart and supply the confirmed tender and payment reference. Posting creates stock issues, an anonymous paid invoice and a receipt together. Reprint from **Receipt history**.
- **Match prior invoices** shows possible matches for a patient by owner, clinician when available, tariff and quantity. Verify the dates, source and invoice before linking, or record why they are unrelated. An unresolved matching invoice for the same visit blocks checkout. Matches across visits and unlinked records produce a warning. Reviewing an existing charge records the allocation without another posting.
- **Return credits** lists proposed credits for new quarantined returns against linked dispenses. Confirm the original receipt, refund reference and reason after refunding the customer. The credit reverses the original line's tax and clinician commission proportionally. Quarantined units stay out of sellable stock. Refer unpaid invoices, prior manual credits, mismatched lines or refunds needing multiple receipts to Finance. No bank transfer is initiated here.
- **Card terminal** queues the outstanding owner balance of an issued patient invoice. Cancellation is possible until the terminal claims the request. Refresh to see the result. While pending, other receipt and payment exchange attempts are blocked for the invoice.

## Terminal adapter

Configure the API with `VET_TERMINAL_TENANT` and `VET_TERMINAL_BRANCH` (UUIDs) and a private `VET_TERMINAL_KEY` of at least 32 random characters shared with a trusted adapter. Use the private API listener over HTTPS. The public proxy blocks internal paths. Every call is a JSON POST to `/api/internal/terminal` with `Authorization: Bearer <VET_TERMINAL_KEY>`. Omit tenant, branch and actor fields. Never include card numbers, PINs or security codes.

1. Send `{"action":"take"}`. An empty queue returns `{"state":"empty"}`. A successful claim returns `state` equal to `taken`, plus `intent`, `lease`, `amountMinor` and `currency`. Persist these securely before driving the terminal. Use the intent as the provider idempotency key.
2. Submit the confirmed outcome with those four values unchanged, a unique transaction reference and action `captured` or `declined`. A confirmed capture creates a Card receipt. A decline releases the balance without a receipt.

```json
{
  "action": "captured",
  "intent": "88d74cfa-7722-4ca6-9e13-53e74bc21de0",
  "lease": "01e84626-ff0c-4402-b71b-642913d81262",
  "amountMinor": 12000,
  "currency": "INR",
  "reference": "TILL-2-TXN-17815"
}
```

Retry a lost callback response with the identical payload. Repeating a confirmed outcome returns the prior result. Conflicting outcomes are rejected. When a device times out, retain the claim, reconcile with the provider and submit only the verified outcome. Lost leases, changed ownership, stale balances and inactive cashiers require investigation before another collection. The adapter protocol needs a separately configured device integration. The SQL tests exercise the protocol without charging a real card.

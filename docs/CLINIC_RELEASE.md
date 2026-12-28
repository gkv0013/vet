# Branch operations through migration 0041

This is a local evaluation release. Upgrade the database, Rust services and Angular app together. Work with fictional data and a backup of any evaluation database. Open **Clinic operations** and select the appropriate tab. Check the branch in that tab before starting a transaction.

| Tab | Staff tasks | Limits |
| --- | --- | --- |
| [Cashier & returns](CHECKOUT_V2.md) | Charge multiple clinicians on one visit, bill walk-ins, match manual invoices, handle return credits and request a terminal collection | Requires a separate adapter to charge a real terminal |
| [Accounts & payroll](FINANCE_V2.md) | Match and close accounts, post exchange differences, revise contracts and payroll rules, record settlements and branch transfers | Same-currency interbranch entries. Bank payouts and statutory filings remain external |
| [Branch care](CLINICAL_V2.md) | Verify and withdraw consent, authorize replacement prescriptions, dispense, record ward observations and accept handovers | PACS links require an independently authenticated viewer and matching study identifiers |
| [Visits & admissions](BRANCH_CARE.md) | Check in a patient, chart care, schedule and record prescribed doses, discharge and track follow-up | Vets and nurses work within the selected branch. [Device drafts](OFFLINE_DRAFTS.md) need manual review and submission |
| [Purchase orders](PURCHASE_ORDERS.md) | Approve multi-line orders, receive lots in parts, return goods, match and settle a bill | One final bill per order |
| [Settlements](SETTLEMENTS.md) | Allocate refunds across receipts, post cross-currency transfers, queue claims and payroll, reconcile responses | Payment and insurer providers require separate credentials and verification |
| Reports, approvals & CRM | Save branch reports, review drafts, assign enquiries, issue owner links and schedule campaigns | No delivery provider enabled by default |

See [online booking and video](ONLINE_ACCESS.md) for public scheduling and optional TURN relay, [hosted checkout](HOSTED_CHECKOUT.md) for verified owner payments and [diagnostics](DIAGNOSTICS.md) for laboratory and PACS intake.

## Reports and approvals

- Choose a date range in the branch time zone. Group counts, quantities or authorized amounts by day, week, month, provider, type or status. Optional type and status filters use exact stored values. Rows stay separated by type and status. Use journal reports for accounting totals. CSV export retrieves all pages.
- Save a named definition for the signed-in user and branch. The dashboard shows the latest definition per name with live counts for the first six on each page. Select a row to rerun its original filters.
- Under **Approval rules**, an administrator chooses a minimum amount for purchase, expense or payroll drafts and selects up to five eligible reviewers in order. The rule applies to new drafts at or above that amount. The author is skipped. Creation fails if no independent reviewer remains.
- Under **Approvals**, the assigned reviewer records a reason for approval or rejection. A rejection blocks posting. Use the original workflow to cancel and replace a rejected draft. After all required approvals, post in the original workflow. Rule changes cannot remove a pending review.

## Owner and reception workflows

1. Open **Lead pipeline** for public requests. Select an open enquiry and record the assignee, stage, next contact date and note. Complete the booking or close the enquiry under Operations. Refresh after a concurrent update.
2. Under **Owner access**, verify the current owner and record evidence. Select one patient and optionally one appointment. Copy the issued private link directly to that owner. Issuing another code replaces the previous patient booking code. Revoke access in the same branch if needed.
3. The portal shows upcoming branch appointments, outstanding amounts for the verified owner's invoices and currently shared summaries. A code allows a single booking change and expires in 24 hours. The page clears after five minutes. Refreshing requires a valid unused code. Revocation cannot erase information already viewed.
4. Record separate campaign authorization under **Contact permissions**. The most recent permission applies to one channel for the patient. Updating or withdrawing permission cancels outstanding queued campaigns for that patient. It cannot recall a payload already handed to a provider.
5. Under **New campaign**, select the channel and up to 100 distinct owners from the authorized audience. Use a unique campaign name and a start time within 90 days. Follow results under **Campaign status**. Review ambiguous provider outcomes before initiating any new delivery.

## Private service adapters

Use the API's private listener over a protected connection. Keep the public proxy block for `/api/internal/`. Each adapter uses a distinct bearer secret of at least 32 random characters plus a deployment-pinned tenant and branch UUID. Use the environment names `VET_<SERVICE>_KEY`, `VET_<SERVICE>_TENANT` and `VET_<SERVICE>_BRANCH`, replacing `<SERVICE>` with `TERMINAL`, `STATEMENT`, `SETTLEMENT`, `DIAGNOSTICS` or `DISPATCH`. Leave these empty to disable the adapter. Never log the bearer secret, recipient, message or clinical details. Each service configuration targets one branch. Send JSON POST requests without tenant, actor or branch fields.

| Endpoint | Contract |
| --- | --- |
| `/api/internal/terminal` | See [terminal protocol](CHECKOUT_V2.md). Send only a tokenized result and provider reference after actual verification. |
| `/api/internal/statement` | Set `VET_STATEMENT_ACTOR` to an active admin or billing user and `VET_STATEMENT_ACCOUNT` to a bank account UUID. Supply `reference` and 1–200 `lines`, each with `day` in YYYY-MM-DD form, a signed decimal `amount` and a line `reference`. Retry with identical content. Changed content for the same statement conflicts. Reconcile the imported feed separately. |
| `/api/internal/dispatch` | Send `{"action":"take","channel":"SMS"}`, with SMS, WhatsApp or Email. An empty queue returns `state=empty`. A successful claim returns `id`, `lease`, recipient, subject and body. Store the claim securely. After delivery or definitive failure, send `action` equal to `delivered` or `failed`, together with that `id`, `lease` and a unique provider `reference`. An identical acknowledgement is safe to repeat. |

A claimed message cannot be automatically taken again or handed to the test bridge. A timeout or lost claim requires investigation using provider evidence. The optional [outbound client](OUTBOUND.md) handles booking confirmation, SMTP and compatible messaging gateways. Settlement and terminal providers require separately deployed adapters.

## Release verification

Use [release checks](RELEASE_CHECKS.md) with the locked project versions. Run `psql -X -v ON_ERROR_STOP=1 -f tests/operations_runner.sql` on an empty, disposable PostgreSQL 17 database with permission to create the test role. This runs migrations 0001–0041 and rolls back fictional data. Run the HTTP suite only on an isolated demo. It changes test records and access codes. Validate production credentials, provider acknowledgements, retention, restore, failover, accessibility, clinical workflows and applicable regional requirements before real use.

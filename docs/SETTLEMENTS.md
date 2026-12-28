# Settlements

Open **Settlements** (التسويات) and select the working branch. Billing staff and administrators can settle returns, submit insurance claims, review claim responses and record remittances. Only administrators can transfer funds across currencies or release payroll instructions. The staff session determines the clinic, actor and allowed branches.

## Record a completed transfer or refund

- **Currency transfers** requires access to both branches. Use a local-currency bank account in each branch, different currencies and the same local business date. Enter the sent and received amounts excluding fees, the confirmed rate in receiving units per sent unit, and the bank reference. The destination amount must equal the converted amount after rounding. Both books post together. Match each side against its statement and record any fee separately. Use Finance for same-currency transfers or to offset an erroneous, unsettled pair before matching or closing the accounts.
- **Consolidation** uses closing rates entered in Finance. Missing rates leave interbranch accounts unresolved. Once both sides translate, consolidation removes reciprocal balances and shows any residual as **Interbranch translation difference**. This is a reporting adjustment.
- **Split refunds** lists outstanding return credits on paid invoices. Review the return and verify external refunds first. Allocate the full credit across 2–30 different original cash, card, transfer or UPI receipts. Leave unused receipts blank. Enter a reason and reference, then confirm. The posting checks available balances and allocates the original tax and commission across the refunds, retaining rounding residuals in the last slice. Any invalid leg rolls back the whole group. Use **Refund history** for the group record and Cashier for a single receipt. Review deposits, insurer payments and unlinked prior refunds separately.

These actions record bank and refund activity that staff verified separately. They never contact a bank or payment terminal.

## Submit a claim or release payroll

1. Configure the private adapter described below. The API refuses to queue instructions for an unconfigured branch.
2. In **Submit claims**, select an authorised claim against an outstanding invoice. Confirm the claim and reference. Alternatively, in **Payroll instructions**, select a posted slip, local bank account and one unpaid liability. Review the full amount before releasing it. Each liability is a separate instruction.
3. Review **Provider status**. A queued request can be cancelled. A taken request is reserved until a definitive response. The application blocks parallel manual posting for that instruction. Check the original staff member’s branch rights and the invoice balance if a queued request remains unavailable.
4. An approval records the adjudicated amount, including any partial approval. Review the invoice’s payer allocation before collecting. Record funds actually received in **Claim collections**. Several remittances may settle one approval, up to the outstanding balance. Resolve any prior unlinked insurance receipts first. A denial closes the claim without a receipt.
5. A confirmed payroll payment posts the bank movement against the selected liability. Match it in Finance. A confirmed payout cannot be offset using the unsettled-payment correction. A definitive failure posts no payment and permits a new request with a new reference.

## Integration contract

Staff use session-authenticated POST requests to `/api/expansion/settlements/query` and `/api/expansion/settlements/command`. Follow the [standard headers and command replay rules](API_CONTRACT.md). Each body supplies `branch` and `action`. Queries accept `q` and `offset`, returning up to 50 `items` and a `more` flag. Each command also requires `confirmed: true` and a reference of 2–70 characters. Refresh rows after a successful command.

| Query action | Command action | Additional command fields |
| --- | --- | --- |
| `claims` | `queueClaim` | Claim `id`, `version` |
| `receivables` | `collectClaim` | Claim `id`, `version`, displayed `remaining`, received `amount` |
| `credits` | `splitRefund` | Return credit `id`, invoice `version`, `reason`, `legs` array of objects with `payment` and `amount` |
| `refunds` | Read only | Group reference, invoice, amount, reason and receipt count |
| `transfers` | `fxTransfer` | Source `account`, branch `destination`, `destinationAccount`, `amount`, `received`, `rate` |
| `payouts` | `queuePayout` | Payslip `id`, `account`, `amount` and `purpose` of `payNet`, `payDeductions` or `payEmployer` |
| `queue` | `cancelRequest` | Queued request `id` |

### Private adapter

Set `VET_SETTLEMENT_TENANT` and `VET_SETTLEMENT_BRANCH` to the deployment’s UUIDs and supply a separate random secret of at least 32 characters as `VET_SETTLEMENT_KEY`. Use the tenant UUID for its home branch. This credential grants access to **both** insurance and payroll instructions in one branch. Give it only to a trusted integration authorised for both. Keep it outside source control, browser clients and logs. The public web proxy blocks internal paths. Use a protected network and encrypted transport to the API.

Send JSON to `POST /api/internal/settlement` with `Authorization: Bearer <secret>`. Omit tenant, branch and actor. The adapter needs its own verified mapping from clinic IDs to provider records, funding accounts and beneficiaries. The application supplies no bank routing credentials or country-specific filing service.

Poll one stream at a time with `{"action":"take","kind":"claim"}` or `{"action":"take","kind":"payroll"}`. An empty stream returns `{"state":"empty"}`. Otherwise the response contains `state: "taken"`, request `id`, opaque `lease`, `kind`, source `version`, staff `reference`, `amount` and `currency`. Claim data includes `claim`, `claimNumber`, `invoice` and `patient`. Payroll includes `slip`, `staff`, `account`, `purpose`, `period` and `through`.

Persist the response before attempting provider execution. Use the request ID as the downstream idempotency key. Return the original request ID, lease and currency with a unique provider reference. For example, a partial approval of an INR 20 claim can be acknowledged as follows.

```json
{
  "action": "approved",
  "id": "01234567-89ab-4def-8123-456789abcdef",
  "lease": "12345678-9abc-4def-8123-456789abcdef",
  "reference": "insurer-demo-456",
  "amount": 15,
  "currency": "INR"
}
```

| Action | Applicable stream | Amount |
| --- | --- | --- |
| `approved` | Claim | Positive, up to requested amount |
| `denied` | Claim | Zero |
| `paid` | Payroll | Exact requested amount |
| `failed` | Either | Zero, only after confirmed non-execution |

Repeat the same final acknowledgement after a lost acknowledgement response. A different outcome for the same lease conflicts. Leases do not expire or return automatically to the queue. If the original take response is lost, the provider outcome is unknown, the posting period closes, or the author loses permissions, stop dispatch for that instruction and reconcile the request and audit records with the provider. Never retry the underlying payment or send a failure response based solely on timeout.

The integration tests in [settlements.sql](../tests/settlements.sql) exercise the database contract with fictional data in the journey suite. No live provider credentials, submissions or payments are included.

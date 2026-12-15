# Clinic operations

These workflows run in the evaluation app under **Clinic operations**. Existing register actions, the work pages, Operations desk and the new workspace use the same database. Use fictional records. The new migrations are 0026 through 0029 and depend on 0025. Rebuild the API, worker and frontend together.

## Where to start

| Task | Steps | Control |
| --- | --- | --- |
| Set charges | As administrator open Charge rules, choose a source and active tariff. Include the stock product for dispensing, supplies or retail and the test for lab work. | A treatment uses its original tariff. The most recent rule applies to open items. Inspect historical manual invoices before enabling billing. |
| Collect care charges | In Checkout choose a patient, select items for one veterinarian, review the price and confirm issue. Leave the settlement as Invoice to collect later. | Clinical signing, lab processing, image acquisition, completed surgery, prevention, dispensing net of recorded returns, issued supplies and inpatient calendar days supply the list. Reused or changed sources fail the whole command. Unlinked admissions use the home clinic. |
| Use a membership | In Checkout choose Apply prepaid visit, select one signed encounter, a current plan and a reason. | One use is deducted and the source is closed. Exclude charge requires a reason and leaves an audit entry. |
| Retail sale | An administrator selects a patient and veterinarian, adds a batch using a product code or lot search, checks quantity, reviews the total and issues. | Only the administrator combines stock and billing authority. A unique receipt reference records a confirmed payment. Cash, card, UPI and transfer selections do not initiate a payment. Use Operations desk for split receipts and refunds. |
| Reprint | Open Receipts and select the invoice. Charge history shows source allocations. | Separate legacy manual invoices cannot be inferred from free text. A return after billing still needs financial review. |
| Restock | Set minimum, target, pack size, supplier and cost. Select a suggested quantity and draft an order. For competing offers, reuse the RFQ number with the same product and quantity, then select one winner. | Suggested units account for draft, approved and partially received orders. Approval, receipt, matching and settlement continue in the existing purchase and finance pages. |
| Manage bins | Store units of a lot under a bin code. Pick the units before issuing, dispensing or moving them. Use Issue to patient to capture consumables. | Bin allocations reserve part of the branch quantity. Normal lot expiry, hold and quantity guards still apply. |
| Review statements | Add an account alias and currency. For foreign accounts add effective rates at that branch, then import the statement. Match the prefixed references in Operations desk. | The account identifies a statement batch. The original currency, rate and local amount are retained. The bank ledger and closing process remain branch-wide. |
| Report | Select dates in Activity report, filter the workflow, choose a grouping and run. Export the displayed page. Use Trial balance for the branch and Consolidated balances as an unrestricted administrator. | Consolidation translates at home-clinic closing rates on the report end date. Missing rates suppress affected totals. No intercompany elimination or realized FX entry is generated. |
| Prepare pay | Add a contract, approve timecards, prepare a payslip for covered dates, review and post it through Payroll. | Base pay uses approved hours. The premium applies to hours beyond the period threshold. Withholding is a configured percentage of gross. Posting retains the existing journal and reserved-hours checks. Site-specific statutory payroll still needs configuration and validation. |
| Link duplicates | From the home clinic link compatible same-owner records to a preferred chart after review. | Aliases retain identifiers and historical transactions. The preferred clinical chart shows linked history. Billing and open work remain on the source patient. |
| Record care | An administrator adds a form with one prompt per line. Clinical staff choose the form and draft a note. Vets sign after review. Add comments or paste findings against a pending accession. | The captured answers retain the form revision. Imported findings enter review. Existing HL7 and FHIR file workflows remain in Exchange log. |
| Request a decision | A vet verifies authority, enters scope and discussion, and creates a private link. Share it directly with the intended owner. | One response or 24 hours ends access. Replacement, cancellation and owner change invalidate old access. A typed response is evidence. A veterinarian must verify authorization in the consent register. Declined responses cannot be verified as authorization. |
| Public intake | Publish a branch link from Booking requests. Open it signed out. Submit a desired date and contact information. Staff log outreach, verify the owner against an existing chart and select a clinician and available time. | Public requests cannot search patients or reserve slots. Confirmation runs normal schedule checks. Reissuing the public link invalidates its predecessor. No public request can access another inquiry. |
| Follow up | Record the owner's consent, channel, delay and text in Follow-ups. Sign a subsequent consultation. Inspect queued Messages. | The rule checks current ownership. Cancellation stops pending automated messages. Actual delivery needs an approved provider. |

## CSV inputs

Use a UTF-8 file with a header. Quote fields containing commas and double embedded quotation marks. Each record occupies a single line. The interface accepts files up to 48,000 bytes within the 64 KiB API request limit. A failing row rolls the import back.

Patient intake accepts up to 100 rows. Use a stable external key. Existing owners match by name and phone. Ambiguous owners, repeat keys and potential duplicate patients require review.

```csv
key,owner,phone,animal,species
demo-01,Fictional Owner,+00000000,Sample,Dog
```

Statements accept up to 200 rows. Amounts are signed decimal units of the account currency. Use an open statement date through the current local business date.

```csv
day,reference,amount
2026-12-10,Sample-001,123.45
2026-12-10,Sample-002,-10.00
```

## Verification and deployment boundaries

Run the complete PostgreSQL suite against a disposable empty database with permission to create the temporary non-bypass role. The runner uses a transaction and rolls back. The volume check reports the 95th percentile of 25 sequential SQL page reads with 10,000 extra fictional patients. This measurement excludes HTTP, network latency, concurrent users and rendering.

```powershell
psql -X -v ON_ERROR_STOP=1 -f tests/operations_runner.sql
```

Run the repository's locked Rust tests, frontend build and unit tests before rollout. The existing disposable Compose API test runner now covers branch queries, replay, public intake, forced row security and operations queries in the load sampler. Use a fresh test stack for the API tests, which create fictional entries and rotate the test clinic's public link.

The build does not certify live terminals, bank synchronization, tax submissions, insurer exchange, WhatsApp, email, SMS, analyzer connectivity, country-specific payroll or production hosting. No provider credentials are included. Confirm deployment secrets, backups and restoration, accessibility, RTL terminology, representative multi-tenant load and local clinical and accounting requirements before enabling real use.

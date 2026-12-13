# Veterinary Workspace operations

This is an evaluation build for fictional records. It adds 57 pages to the existing 96. Start the application with Start-Veterinary.cmd, then sign in to the demo clinic as admin@demo.vet for the complete directory. The doctor account has a smaller menu. Links below assume the default port.

## Phase 2

Follow the [hospital walkthrough](PHASE_2.md) for patient booking codes, reminder consent, note amendments, lab recollection, stock selection and the transition to inpatient care. Apply through migration 0017.

## Follow a visit across departments

1. On **Today**, check in a booking. Under the veterinarian account, choose **Open visit**. Compare the appointment time, owner, branch and patient alerts before entering a note. Reception opens the queue, billing opens invoices and inventory opens dispensing. Clinical staff open consultations.
2. Create the consultation and save. **Review note** opens the same entry. Use the veterinarian account to sign. Queue staff advance the token through Called, Consulting and Completed. This closes the matching appointment.
3. Use the visit navigation for orders and results. The numbers count linked entries visible to the current role. A result inherits the order's visit. A linked treatment can generate an estimate. A receipt inherits the invoice link. Completing a queue token does not sign clinical records or settle a bill.
4. On the patient's chart, follow a linked entry to its details. Use **All records** to leave this visit. Opening another booking for the same animal shows that booking's own work.
5. Old standalone records remain independent. The system does not infer links using the animal and date. Existing queue tokens with an appointment reference still appear on the corresponding visit.

A veterinarian must sign or reject a diagnostic result, sign an encounter, authorize a prescription, advance an operation through completion, confirm aftercare and review or issue travel records. Clinical attestation states in the consultation, prescription and travel registers are also restricted to veterinarians. Other permissions remain role-specific.

## Start here

1. **Clinic setup**. Use the existing clinic as the default site. Add a branch for another currency. All branches use the clinic time zone. Set its document prefix and inclusive or exclusive tax display. The tax percentage comes from the clinic's Taxes master.
2. **Doctor scheduling**. Publish a shift for an active veterinarian. Open Available slots and select a time. Choose the animal and service, then save the appointment. Mark it arrived on Today to issue a queue token. A walk-in can also receive a token directly. Once a veterinarian has a rota, bookings must fall within a published shift. Unassigned bookings are permitted. A proposed waitlist time is checked again at booking.
3. **Pricing**. Add a service in Masters and a base tariff under Billing setup. An optional local rate can match the branch, veterinarian, payer and species. Select an active base tariff when quoting. The most specific matching local rate wins, followed by the latest effective date. Equal priority ties stop the quote. Different currencies require explicit prices. A package is a priced line, without automatic component bundling.
4. **Commissions**. Create an effective rule for a doctor before preparing the estimate. A service-specific rate wins over a general rate. Choose fixed per unit or percentage of the original gross or discounted tax-exclusive amount. Issue the estimate and record a receipt. The earning is calculated at issue or proportionately on collections. Refunds create a separate adjustment. Approval posts commission expense and settlement transfers it to payroll clearing.
5. **Cashier**. Issuing an invoice posts the receivable and preserves the quote. Record externally verified receipts or apply a matching deposit. Refunds record a cash credit against the original payment. Reports show posting activity for the selected date and outstanding balances across all dates. Each currency stays separate.
6. **Clinical services**. Create an encounter and sign it, send a laboratory or imaging order through its stages, then attach and review the result. Use Treatment charges to create a linked estimate. The legacy registers remain documentation. Saving them does not create a financial or stock transaction.
7. **Inventory**. Add a product and supplier in Masters, approve a purchase order, receive a lot and check Stock balances. Authorise a prescription against the product, then dispense from an available lot in the correct branch. Returns enter quarantine. Always verify product and quantity independently in this evaluation build.
8. **Owner access**. Publish a clinician-approved plain-text summary. Copy the code shown once and deliver it separately to the verified recipient. Owner access appears on the sign-in screen. The code grants access to that summary alone until expiry or revocation. Revoke and reissue if the code is lost. Anyone holding it can read the summary while valid.

## Menu and shortcuts

| Module | Submodule | Pages |
| --- | --- | --- |
| Clinic setup | Locations & policy | [Branches](http://localhost:8080/work/branch) · [Country & document rules](http://localhost:8080/work/policy) |
| Clinic setup | Patient administration | [Ownership transfers](http://localhost:8080/work/ownership) · [Duplicate review](http://localhost:8080/work/duplicate) |
| Doctor scheduling | Doctor availability | [Doctor shifts](http://localhost:8080/work/shift) · [Leave & closures](http://localhost:8080/work/block) · [Available slots](http://localhost:8080/work/slots) |
| Doctor scheduling | Reception desk | [Token queue](http://localhost:8080/work/queue) · [Waitlist offers](http://localhost:8080/work/offer) |
| Tariff management | Rates & quotations | [Price rules](http://localhost:8080/work/rate) · [Estimates & invoices](http://localhost:8080/work/invoice) |
| Cashier | Collections | [Advance deposits](http://localhost:8080/work/deposit) · [Receipts](http://localhost:8080/work/payment) · [Refunds & credits](http://localhost:8080/work/refund) |
| Insurance & plans | Coverage | [Insurance claims](http://localhost:8080/work/claim) · [Memberships](http://localhost:8080/work/plan) · [Benefit use](http://localhost:8080/work/redeem) |
| Commissions | Provider earnings | [Commission rules](http://localhost:8080/work/rule) · [Review & settlement](http://localhost:8080/work/earning) |
| Finance & reports | Accounts | [Journal](http://localhost:8080/work/journal) · [Operating expenses](http://localhost:8080/work/expense) · [Branch performance](http://localhost:8080/work/report) |
| Staff & payroll | Staff & payroll | [Attendance](http://localhost:8080/work/timecard) · [Payroll runs](http://localhost:8080/work/payroll) |
| Purchasing | Procurement | [Purchase orders](http://localhost:8080/work/purchase) · [Goods receipts](http://localhost:8080/work/lot) |
| Pharmacy fulfilment | Stock ledger | [Transfers & issues](http://localhost:8080/work/movement) · [Stock by batch](http://localhost:8080/work/balance) · [Dispensing](http://localhost:8080/work/dispense) · [Patient returns](http://localhost:8080/work/return) |
| Clinical services | Orders & treatment | [Note templates](http://localhost:8080/work/template) · [Clinical encounters](http://localhost:8080/work/encounter) · [Prescription review](http://localhost:8080/work/prescription) · [Charge review](http://localhost:8080/work/treatment) · [Theatre list](http://localhost:8080/work/surgery) · [Anaesthesia chart](http://localhost:8080/work/anaesthesia) |
| Clinical services | Diagnostics | [Laboratory orders](http://localhost:8080/work/lab) · [Imaging studies](http://localhost:8080/work/imaging) · [Results & sign-off](http://localhost:8080/work/result) |
| Animal programmes | Prevention & support | [Vaccines & deworming](http://localhost:8080/work/prevention) · [Microchip registration](http://localhost:8080/work/chip) · [Blood bank](http://localhost:8080/work/blood) · [Blood unit allocation](http://localhost:8080/work/transfusion) · [Diet & rehabilitation](http://localhost:8080/work/planCare) |
| Animal programmes | Field & facilities | [Boarding & grooming](http://localhost:8080/work/stay) · [Ambulance & home visits](http://localhost:8080/work/field) · [Herd campaigns](http://localhost:8080/work/herd) · [Campaign progress](http://localhost:8080/work/campaign) · [Equine billing shares](http://localhost:8080/work/equine) |
| Animal programmes | Life events | [Breeding & reproduction](http://localhost:8080/work/breeding) · [Rescue & adoption](http://localhost:8080/work/adoption) · [Travel documents](http://localhost:8080/work/travel) · [Mortality & aftercare](http://localhost:8080/work/aftercare) |
| Owner services | Client contact | [Communication queue](http://localhost:8080/work/message) · [Owner access](http://localhost:8080/work/share) · [Teleconsultations](http://localhost:8080/work/video) |
| Data exchange | Integrations | [Interface queue](http://localhost:8080/work/exchange) |

## Boundaries for evaluation

- Clinic isolation applies to these records, journal and history. Branches are operational filters in the same tenant. A branch does not have a separate access boundary. The Angular workspace reads permitted sections in pages. Large deployments still require representative load testing and a review of branch access controls.
- Country selection covers 18 presets and 17 currencies. Rates and tax settings are entered by an administrator. The language setting records a preference. It does not translate the interface or generate statutory documents. No live foreign exchange, statutory payroll deductions, fiscal submission, legal invoice certification or regulatory compliance has been verified.
- Receipts, insurance decisions, claims, message delivery, video links and integration events record work handled externally. No provider is contacted. Accounting is a journal for selected events with a simple payroll calculation. Stock valuation, full general ledger closing, payment network settlement and allocation of actual separate payer balances are outside this build.
- Specialty screens support structured records and workflow actions. They do not provide clinical decision support, automated device acquisition, image interpretation, laboratory interfaces, electronic prescribing networks, legally binding signatures or medical validation. Duplicate review keeps both patient histories.
- The existing whiteboard and registers keep their independent records. No historical register is silently converted into an invoice, order or stock movement.

## Reproduce the checks

Use PostgreSQL 17 and an empty disposable database with a role able to create roles and schema objects. From the project root run `psql -X -d <empty_test_database> -f tests/operations_runner.sql`. The runner creates a test role and loads all migrations in one transaction, checks the new workflows under the restricted role and rolls back. It should print a verification notice. Do not use a clinical database for tests.

Run `python -B -m unittest discover -s tests -p test_docker_launcher.py` for the launcher tests. The launcher now verifies the operations API after signing in and checking the whiteboard. Rebuild the web and API containers together. Preserve the existing environment file and data volume. Back up any persistent demo data before applying migrations.

The local checks for this package used PostgreSQL 17, strict offline Angular template compilation with the available Angular 21 compiler, and a simulated browser with PostgreSQL fixtures and simulated HTTP. The latter opened 27 module directories, checked 153 unique links and exercised 57 new routes, 52 creation forms and the booking handoff. The pinned Angular 22 build, Rust compilation and live Docker integration remain unverified.

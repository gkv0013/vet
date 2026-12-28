# Veterinary Workspace delivery guide

**28 December 2026 · Evaluation build · Migrations through 0041**

See [new branch workflows](CLINIC_RELEASE.md), [self-service booking and calls](ONLINE_ACCESS.md) and [encrypted device drafts](OFFLINE_DRAFTS.md). The standard test run uses fictional records and simulated provider responses.

See the [branch release guide](CLINIC_RELEASE.md) for checkout, account reconciliation, payroll, prescribing, ward care, approvals, owner access, CRM and private provider interfaces. Branch-scoped staff use the dedicated branch tabs for permitted clinical work. The older clinic-wide routes remain restricted.

Use fictional data. Run **Start-Veterinary.cmd** in the Veterinary project to build the three application services against the upgraded database. Check [readiness](http://localhost:8080/api/ready) and sign in at [the local app](http://localhost:8080). Preserve the deployment keys and database volume on upgrades. Follow the [release checks](RELEASE_CHECKS.md) before using any external service.

## Where to start

Use [Clinic operations](CLINIC_OPERATIONS.md) for branch-scoped clinical work, charging, retail, inventory, payroll, statement feeds, public booking requests and owner decisions. The sections below describe the complementary desk workflows.

Choose **Operations desk** and a branch. On phones use the section picker. Sign in with the appropriate role. For example, use a veterinarian to create a product rule and an administrator to review leave. A permission may grant a view without granting an action.

| Section | Evaluation workflow | Boundary |
| --- | --- | --- |
| Staff access and My security | An admin can restrict any new non-admin invitation to a branch. Enrol an authenticator, store the eight single-use codes offline and test recovery on a separate account. | Restricted staff can use permitted desk and clinic operations sections and account security. Clinic-wide routes, including full prescribing and ward charts, are unavailable to them. Existing unscoped accounts remain clinic-wide. |
| [Branch visits](http://localhost:8080/desk?view=visits) and Contact log | Reception, nurses and veterinarians can record outreach against a visit with `contact`. | Records outcomes entered by staff. No call is placed. |
| Specialty & ICU rounds | A vet can schedule `carePlan` and record `completePlan`. Vets and nurses can log `fluid` intake or output in mL. Review under [Rounds](http://localhost:8080/desk?view=rounds). | A dated visit review and fluid observations. No device monitoring, alarms, automated orders or specialty-specific decision support. |
| [Product directory](http://localhost:8080/desk?view=products) and Prescription rules | A vet chooses a product, enters a second product code and documents `excludePair`. Review open prescriptions during authorization and dispensing. Retire with a reason using `retirePair`. | Only configured pairs in that branch are checked. No licensed interaction database, inferred dosing or guarantee of clinical safety. |
| [Batch checks](http://localhost:8080/desk?view=materials) and Cold chain log | Inventory or admin can record `temperature` and `holdLot`. Only an admin can `releaseLot`. Print a receipt from Goods receipts and search the batch by barcode. | A hold blocks issues and dispensing. Temperature is manual. Code 39 supports 1–24 uppercase letters, digits, hyphens or periods. Test the printer, label stock and scanner locally. |
| [Attendance & credentials](http://localhost:8080/desk?view=team) and Leave & payroll review | Clock in and out on your own entry. Request leave. A different admin can approve or decline, or use `grossPay` on a completed shift with an hourly rate. Admins can record `credential` evidence and expiry for vets and nurses. | The review records evidence supplied by staff. No professional register lookup, statutory deductions, bank payout or automatic suspension. |
| [Invoices & claims review](http://localhost:8080/desk?view=remittance) and Review history | Billing or admin records `supplierBill` against exact net receipts or `adjudicate` against an eligible claim with a decision reference and amount. | Internal evidence only. Collect actual receipts in the cashier workflow. No payer decision or bank instruction is transmitted. |
| Financial statements, General ledger and Bank reconciliation | Review and reconcile CSV or booked camt.053.001.08 samples. Export original amounts with optional manually converted values. | One branch bank account. See [accounting](ACCOUNTING.md) for file and rounding limits. No live feed or consolidated statutory books. |
| Country review and Exchange log | Use India/INR, UAE/AED, Saudi Arabia/SAR or UK/GBP profiles. Test unsigned invoice UBL, FHIR order/claim files, Stripe test payment, WhatsApp test template and email/SMS validation. | Only the first two tenants are seeded. Create Saudi and UK branches. The [provider configuration](OPERATIONS_DESK.md) is opt-in. No provider or authority has certified these exchanges. |

## Patient and owner tasks

1. In the patient chart open **Create booking code**, expand **Household portal**, verify the owner and document consent covering all pets. Issue a code privately. On the login screen select **Owner access**. This code lasts 24 hours. It lists pets, up to ten upcoming appointments per pet for the branch and outstanding owner amounts on invoices created since issuance. Reissue or revoke access in the chart. Test revocation immediately. A booking code and a shared clinical summary remain separate.
2. Open a consultation from a visit and expand **Offline draft and note search**. A local encrypted file stores the four note fields. To recover, reopen the same visit, patient, clinic and user. Inspect before applying to an empty draft. Losing the passphrase prevents recovery. This works for a form already open during an interruption. It does not start the whole application offline or synchronize changes.
3. Passage search is local. **Suggest passages for review** optionally uses an already available on-device English browser model. Only original sentences at valid returned indices appear, in source order. No generated text is entered into a note. Verify the full source. The model may omit important context. Automated checks use a simulated model. Test availability and quality on the intended device.
4. In a planned or active video consultation, the assigned veterinarian opens the room. The owner opens [/room.html](http://localhost:8080/room.html) on the same deployment and enters the privately shared five-minute code. Confirm identities and consent separately before sharing media. End the call to stop the devices. Use localhost for evaluation or a secure HTTPS origin for remote browsers. Direct WebRTC requires a compatible network. Peers may see connection addresses. There is no relay, recording, remote termination guarantee or transfer of media through the API.
5. In imaging order details choose a fictional DICOM file for a local preview. Supported files use a Part 10 header, Explicit VR Little Endian, one unsigned monochrome frame and 8 or 16 allocated bits, up to 24 MB and 8,388,608 pixels. Confirm the file matches the case manually. No PACS upload, clinical windowing, measurements or diagnostic validation.

## Laboratory exchange test

Export a processing lab order as FHIR ServiceRequest. From **Exchange log** open Import. Load a JSON DiagnosticReport or an isolated UTF-8 HL7 v2.5.1 ORU^R01 test file. Use MSH-11 T, MSH-10 unique message ID, PID-3 patient UUID and OBR-2 placer order UUID matching the export. Include OBR-4 and one to 100 consecutive final OBX segments with NM, ST or TX values. Use a single patient, one order and no field repetitions or escapes. The adapter retains individual result labels, values, units, ranges and flags in the conclusion. It is a limited review copy. Compare against the source before submission. A patient or order mismatch must be rejected. A successful import still requires clinician review.

## What remains before a real rollout

| Area | Evidence or work still required |
| --- | --- |
| Deployment | Verify the Windows Docker build, migration of a backed-up evaluation copy, secure ingress and rollback at the deployment site. |
| Scale and operations | Run the longer workflow and representative multi-tenant workloads. Record tail latency, pool waits, memory and recovery. Verify alert delivery and perform a timed restore from an independent encrypted offsite copy. |
| Access and clinical governance | Extend full clinical navigation under branch-specific grants if required. Independently verify credentials, clinical rules, signed workflows, privacy, consent, audit retention and recovery. Arrange an independent security assessment and clinical user acceptance. |
| Providers and devices | Test real provider sandboxes with approved test accounts and local standards. Validate payer and ERP mappings, regional rules and signing. Connect and test each laboratory, archive, video relay, payment provider and messaging service before using it. |
| Usability | Test on physical phones, tablets, scanners, screen readers and slow networks. Validate Arabic terminology, right-to-left forms and printed documents with fluent clinic staff before rollout. |
| Coverage | [Explicit actions](REGISTER_TRANSACTIONS.md) connect 59 supplementary registers to operational forms and internal decisions. Appointments retain their booking workflow. Verify each enabled variant with fictional data. Some editor lookups, reports, visit context and slot views still retrieve multiple pages. Household access, staff payroll, specialist workflows, assistive tools and offline operation have the limits listed above. |

## Verification

See the [verification history](https://github.com/gkv0013/vet/actions) for each commit. The pipeline builds Angular and Rust, starts a disposable Docker stack, exercises HTTP and PostgreSQL checks, verifies backup recovery, tests synthetic video and inspects responsive layouts in Chromium. A passing run applies to its own commit and fixtures. It cannot establish real-site capacity or clinical, financial or regulatory approval.

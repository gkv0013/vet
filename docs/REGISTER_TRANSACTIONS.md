# Register transactions

Migration 0025 adds actions to 59 saved registers. Appointments already book time and issue a queue token on arrival. They continue through Today. Use fictional records only. Upgrade PostgreSQL, the API, worker and UI together with Start-Veterinary.cmd.

## From a record to an action

1. Select the register, enter the document and save. Changing a documented state to issued, supplied or paid never posts a transaction.
2. Open **View record → Transactions**. A named action opens a confirmation with a decision or reference. **Review transaction** opens the existing operational form. Review the source, select the authoritative clinic references and confirm the form. A signed document and an operational signature remain separate.
3. Reopen the source for the actor, date, document version, decision and result ID. **Open linked work** shows the current operational state and the permitted next steps. Open **All modules → Register tasks** for cases awaiting another decision. Your assignments appear first. Search by record title, register ID or assigned staff name.
4. An outdated version or transaction step requires a refresh. Check the source before retrying after a timeout. An identical request with its original command key returns the same receipt. Private summary and invitation codes appear once. Revoke or reissue through Owner access or Staff access if necessary.

Use a separate source record for each new transaction. Later documentation changes preserve earlier evidence. The record title, descriptive status and supporting notes can differ from the snapshot at the time of execution. Protected subject and monetary references cannot be reassigned. Use the operational cancellation, return, reversal or amendment workflow for corrections.

## Coverage and limits

IDs in fields without a picker are clinic UUIDs. Copy them from **Source ID**, the operational detail, the patient chart or the appropriate master. A missing or foreign reference cannot be used as authority. Use the enabled workflow for other variants.

| Registers | Explicit action and result |
| --- | --- |
| Clients, patients | Create an owner or animal. Check for an existing identity first. Animals require an owner and active species. Contact data and alerts are carried over. A free-text external identifier is not treated as a verified chip. |
| Animal groups, farm health | Create a herd campaign. Match the keeper, premises and group for farm work. Use Campaign progress to record coverage. |
| Appointments, waitlist, intake, triage | Today manages booking and arrival. Make a timed waitlist offer, assign intake for clinical review or issue a queue token for an assessed priority. Complete intake with review notes. |
| Consultations, problems, care plans | Create an encounter for review, activate or resolve a patient problem, or activate and complete a care plan. Clinical staff order individual tasks separately. |
| Consents, referrals | A vet verifies an authorized decision with owner, decision time and signature evidence. Withdrawal blocks subsequent linked procedures. A referral creates a follow-up requiring the specialist response and return-care owner. No records are sent externally. |
| Admissions, inpatient care, observations | Admit to the main ward or schedule one task on an active admission. Medication tasks need a live prescription ID. For direct measurements use Weight in kg, Temperature in °C, Pulse in bpm or Respirations in breaths/min. Use the current admission ID and actual observer. |
| Handovers, discharges | Offer responsibility to another active clinician or begin discharge preparation. The recipient accepts on the whiteboard. The checklist and actual departure remain separate. |
| Surgery, anesthesia, dentistry | Use the verified consent register ID for a theatre booking. Start anesthesia against the surgery ID. Dental scheduling creates a ward procedure from proposed procedures and review due time, with matching encounter and consent. |
| Laboratory, imaging, result reviews | Create orders against a matching encounter and inherit its visit. Match a laboratory master by code, name or ID. Submit a report for sign-off with the order ID and external report reference. |
| Prescriptions, dispensing | A vet prepares a prescription with a matching product name, code or ID. Authorize it separately after reviewing alerts. Dispense from the matching lot against the remaining prescription balance. |
| Medication administrations, controlled drugs | Complete a scheduled medication occurrence created through this register with the matching order and performer. A vet requests independent witnessing of an existing stock event. The named witness confirms it. Neither action debits stock again. |
| Preventive care, chronic specialty care, rehabilitation, telehealth | Record vaccination or deworming through Prevention. Open and complete specialty follow-up with outcomes. Use the nutrition or rehabilitation plan and video scheduling forms for those service types. |
| Travel certificates, end of life, infection control | Prepare internal travel or aftercare work for review. A vet activates documented isolation precautions and later clears them. No government submission or automated isolation enforcement. |
| Food-chain restrictions, exotic care | Activate a treatment-linked restriction or assign a husbandry review for an animal or group. Permanent restrictions cannot be released. Temporary release requires the original time threshold and evidence. These cases do not control external shipments. |
| Equine field care, shelters, reproduction | Schedule field service for one patient UUID or create an adoption or breeding case. Update progress in Animal programmes. |
| Inventory, purchasing | Without a batch number an administrator can create a product master. With a batch number receive against an approved purchase. Match the purchase supplier master to the named supplier client. Review one product line per purchase. |
| Stock movements, recalls | Use the matching receipt, dispense, patient return, transfer or outbound issue form. Quantities are positive. Adjustment reconciles an existing movement and its reason without debiting stock twice. A recall holds up to 100 same-product lot UUIDs separated by commas or whitespace. Release through Batch checks with administrator review before reconciling. |
| Estimates, invoices, insurance, wellness plans | Rebuild priced lines with active tariffs and calculate a quote. Issue through the linked invoice after review. Claims require an invoice for the same owner and patient. Memberships track benefit redemption. Internal documents have no fiscal certification. |
| Payments | Record a receipt, deposit or refund for the matching owner, amount and currency. An administrator can close a finished local cash day with branch, opening amount and recorded count. Receivable follow-up uses the cashier review queue. No bank or provider instruction is sent. |
| Communications, owner portal | Queue a consent-backed message for a supported channel or publish a time-limited single-patient summary for a verified owner. Supply one animal UUID in patient scope. Delivery and household grants remain separate. |
| Boarding, grooming and retail, resources and staffing | Create a stay, publish a single staff shift, or reserve and release a named branch resource with a bounded time window. Reservations block overlaps with other register reservations for that name. They do not alter kennel capacity. |
| Quality incidents, reports | Assign investigation, then verify investigation and corrective actions. Generate clinic-wide counts of documents created in a period of up to 366 days and how many have started transactions. This is an activity count, independent of the narrative report definition. |
| Configuration, users, integrations | Create a document policy, provision an inactive invitation for an existing non-admin role, or enqueue a local interface record. For invitations use a branch UUID or the exact scope clinic. Activation and provider exchanges remain separate. |
| Privacy and documents, platform operations | Open a review, approve or reject, then verify delivery evidence or change evidence. Approval records the decision. It cannot delete files, disclose records, execute a deployment or restore a database. |

## Verification

Run the disposable PostgreSQL suite from the repository root using `psql -X -v ON_ERROR_STOP=1 -f tests/operations_runner.sql`. It runs under a restricted test role and rolls back. The register cases cover linked payments, stock and prescription balances, rejected commands, ward work, consent, witnesses, invitations, reservation conflicts and isolation. Also run the locked Rust tests, Angular tests and production build, API suite and browser suite before rollout. A catalog mapping alone does not establish end-to-end validation of every variant.

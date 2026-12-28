# Branch clinical care

Migration 0032 extends the branch-restricted workspace. It depends on the shared batch availability check from migration 0030. A branch-only session stays on its assigned branch. It has no general access to register endpoints.

## Clinical workflows

| Task | Steps | Safeguards |
| --- | --- | --- |
| Verify an owner decision | A vet creates a private link in Clinic operations → Owner decisions. After the owner responds, open Branch clinical care → Consent review. Read the complete scope, discussion, authority and typed evidence. Record a review note and confirm. | The link and immutable response must belong to this branch. Edited records and declined responses cannot be verified here. The register still validates the owner, document version, decision time and transaction step. Withdrawal is a separate recorded decision. |
| Prescribe | As a vet choose Prescribe and select the patient. Enter a product, quantity, route, frequency, instructions and last dispensing date. Review the draft, alerts and weight in Prescriptions before authorizing. | Branch-restricted staff can see patients linked by branch appointments or work. Changed patient data requires refresh. Changed weight or alerts require a replacement draft. Open prescriptions and configured product exclusions are checked when authorizing. |
| Replace an order | The prescriber selects an authorized or partially dispensed order. Enter a different product, all replacement instructions, new units and the clinical reason. Confirm deliberately. | Prior fills stay on the source order. Approval stops its outstanding balance and creates an authorized replacement atomically. A failed replacement leaves the original status and remaining balance intact. The software makes no dose or equivalence determination. |
| Dispense | A vet or inventory worker chooses an authorized order, checks the batch and expiry, and records a quantity and reference. | The list excludes unavailable, held and bin-reserved units. The command rechecks availability, patient alerts, product conflicts, expiry and authorized balance. The existing dispensing and billing history is retained. |
| Ward work | Vets and nurses can review occupied beds, record measurements, assess condition, review observations, complete non-medication care tasks and hand over a shift. | Admission, task and handover versions are checked. Only the named active recipient can accept a pending handover. Exceptions need a reason. Completed outcomes cannot be overwritten. Medication administration stays in its dedicated workflow. |

An administrator can review orders and inpatient lists. This section does not let the administrator sign medical decisions or initiate a substitution. Full discharge, admissions, medication administration, lab device connectivity and other specialist workflows remain separate. Patient alerts and branch product exclusions do not replace a licensed interaction database or veterinary judgment.

## PACS links

An administrator selects the branch and uses **PACS viewer** to approve an HTTPS host with an optional simple path. Keep credentials and tokens out of the URL. User information, custom ports, query parameters and fragments are rejected. Changing or disabling the viewer prevents new launches from old study links. A veterinarian must unlink and verify the study again before using the new destination.

Under **PACS studies**, the veterinarian checks the patient and imaging order against the archive and enters the DICOM Study Instance UID. The order must be acquired, under review or reported. A UID can have one active link per branch. **Prepare viewer link** records the request and displays a separate link. Only clicking **Open approved viewer** sends the UID to the external viewer as the `StudyInstanceUIDs` query parameter. No patient name is added. Configuration, linking, unlinking and link preparation are recorded with the actor and branch.

This requires a compatible external viewer and its own access controls. A prepared URL cannot be revoked by the clinic application. Link preparation does not confirm that the archive was opened. No DICOM files, credentials or images are imported and no remote study identity check runs.

## API

Use POST `/api/expansion/clinical/query` with a branch UUID, an action and optional q and offset. Supported views are `decisions`, `patients`, `orders`, `products`, `lots`, `ward`, `observations`, `tasks`, `team`, `viewer` and `imaging`. Include the order ID for lots and the admission ID for observations and tasks.

Use POST `/api/expansion/clinical/command` with CSRF protection, a fresh UUID Idempotency-Key for each new decision and the identifiers, versions and action-specific inputs shown on the form. Reuse the same key for a retry. The server resolves the actor from the current session. Commands and audit events share one transaction.

Use `setViewer` and `disableViewer` with the current viewer revision. Use `linkStudy`, `unlinkStudy` and `viewStudy` with the imaging order ID and version, viewer revision and current attachment ID if present. Send the UID as a string. Every decision requires confirmation. A reason is required for configuration and link changes.

The disposable PostgreSQL runner includes `tests/clinical_v2.sql`. Its fictional fixtures exercise branch-only verification, rejection outside scope, withdrawal, prescription approval, atomic replacement failure, bin reservations, dispensing, measurements, handover acceptance, PACS URL and UID validation, viewer deactivation and stale record handling.

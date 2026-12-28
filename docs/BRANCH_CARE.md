# Branch care

Use **Branch care** as a veterinarian or nurse. A branch assignment limits visits, records, prescribers, nurses and inpatient care to that branch. Staff with clinic-wide clinical access select a branch first. Each action requires confirmation.

## Walkthrough

1. Open **Visit queue**. Find a confirmed appointment and check in the patient on arrival. Call the patient and start the consultation. **Clinical history** shows the branch's encounters, signed clarifications, tests and prescriptions.
2. The assigned veterinarian opens **Draft consultation** and records the history, examination, assessment and plan. Revise a draft with a reason. To admit the patient, select **Admit** during the consultation and choose a ward, bed and optional nurse. Sign the note and complete the visit. A later clarification appends a signed entry.
3. Open **Inpatients**. Schedule care or open **Care schedule** and record an outcome. Device-local date and time inputs are converted into exact timestamps. Staff should check the device time zone.
4. Use the existing clinical prescription workflow to prescribe and authorise a product. In **Medication orders** the prescriber schedules each occurrence against the selected order. Enter the exact quantity, unit, due time and monitoring instructions. The route and frequency come from the prescription.
5. In **Care schedule** a nurse or veterinarian can record a completed, held or unperformed occurrence. Re-enter quantity, unit and route for a completed dose. Record the actual time and a note for every outcome. Only veterinarians can cancel. Use dispensing for inventory movements.
6. The veterinarian approves discharge instructions, reconciled medicines, an assigned veterinarian and a follow-up due date. Record the owner discussion for that plan. Revisions require a new discussion. Resolve pending tasks, unaccepted handovers, unsigned encounter notes, open linked prescriptions and critical reports before recording routine departure.
7. In **Continuing care** the assigned veterinarian records a follow-up outcome. The outcome and the original plan remain visible. Schedule any required appointment separately.

## Controls and limits

Each occurrence has a prescriber-defined quantity and unit. The server verifies the order, product, route, expiration date in branch time, reviewed alerts and recorded weight. Existing product exclusions apply. Two scheduled or completed doses for the same order, stay and instant are rejected. Version checks prevent overwriting a concurrent change. The normal task endpoint cannot complete a linked medication occurrence.

This evaluation build has no clinical dose tables. It does not calculate an appropriate dose, infer intervals from free text, verify cumulative exposure or decide whether an exception is safe. It neither converts units nor substitutes a product automatically. Legacy medication tasks without a linked prescription retain their original workflow. The departure action covers routine departures only.

## Integration

The authenticated expansion endpoints are `POST /api/expansion/ward/query` and `POST /api/expansion/ward/command`. The query action selects `visits`, `stays`, `continuing`, `chart`, `tasks`, `orders`, `clinicians` or `nurses`. Pass an appointment or admission ID to select a chart, and an admission ID for orders or tasks. Commands require `checked`, current versions, and the branch. Existing application roles, tenant policies, audit trails, command receipts and database transactions apply.

The regression fixture in `tests/branch_care.sql` exercises a scoped visit through follow-up and rejects access across branches, stale changes, duplicate occurrences, generic completion of a linked dose, quantity and unit mismatches, altered alerts and premature departure.

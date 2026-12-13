# Core hospital workflows

Use the dedicated work screens for clinical actions. The 60 documentation registers remain available. A register entry on its own has no effect on orders, stock, signatures or admission status.

Start the Docker demo with **Start-Veterinary.cmd**. Use fictional data and the existing demo password. Update the API, web, worker and database together through migration 0017. Back up an existing installation before changing its schema.

## Walk through a visit

| Step | Where to go | What to verify |
| --- | --- | --- |
| 1. Publish hours | Administrator or reception → [Doctor shifts](http://localhost:8080/work/shift) | Select a branch, active veterinarian and future hours. Set a slot length and enter the room if it is shared. |
| 2. Book | Patient chart → **Create booking code** | Choose the branch. Give the one-use code to the verified owner privately. In a separate signed-out browser choose **Manage an appointment**, paste the code, choose a date and confirm a slot. Verify it on the clinic's **Today** screen for that date. |
| 3. Manage | **Today** → **Manage owner access** | For a future appointment, issue a code to reschedule or cancel. Record the contact channel and consent reference to queue a reminder. The reminder is due 24 hours before the visit or immediately if it starts sooner. Staff handle delivery and record the outcome under [Messages](http://localhost:8080/work/message). |
| 4. Check in | **Today** → **Check in** → **Open visit** | Check the patient's name, owner, clinician, branch and alerts. Advance the token as the patient moves through the clinic. The visit links subsequent work to this particular appointment. |
| 5. Document | **Consultation** → create note | Capture subjective history, examination, assessment and plan. A nurse or vet may revise a draft with a reason. A vet signs. For a correction, add a signed addendum. Expand History to see the recorded versions. A draft blocks completion of the token. |
| 6. Order and report | **Lab** → **Results** | Choose a test and specimen from Masters. Record the accession, collect and process. If unsuitable, request recollection with a reason. Enter the result against the order and mark priority. A vet signs or rejects. For a signed result, a vet or nurse records the contact, discussion and follow-up. |
| 7. Supply | **Prescription** → **Dispensing** | Choose a product, instructions, units and any route, frequency and final supply date. A vet reviews patient alerts and authorises. Verify the patient and select an unexpired batch at this branch. A partial issue leaves a balance. Stopping a prescription requires a vet and a reason. |
| 8. Admit | **Admit from visit** → inpatient record | Confirm the prefilled patient, attending vet and reason. Choose ward and bed. The record links back to the consultation, results and prescriptions. Direct whiteboard admission is still available for cases without a preceding appointment. |
| 9. Monitor | **Observations** → **Care** → **Handover** | Record any measured weight, temperature, pulse and respiration rate. Enter corrections as new observations. Schedule care separately, record outcomes, hand over to another staff member and confirm acceptance. |
| 10. Discharge | **Discharge** → **Continuing care** | Complete the checklist and medical approval. Resolve draft notes, outstanding prescriptions and critical reports before routine departure. An attending veterinarian must own pending visit diagnostics. Check continuing care until all outstanding items are resolved. |

## What staff should know

- An owner code is scoped to one patient and the current owner. It expires after 24 hours and permits one successful action. Reissue replaces the previous code. A change to the appointment invalidates a management code. A change of ownership revokes access. The booking window runs through 60 days ahead in clinic time. An owner can only choose a published, currently available slot. Rescheduling retains the visit length.
- For the dispensing walkthrough, create a supplier and product in Masters, approve a purchase and receive a batch with an expiry date at the prescribing branch. Review the remaining prescription quantity and stock separately. Earlier expiry dates appear first. An alert change requires a new review. A return uses the existing returns workflow.
- Observation entries record the staff member and server time. The inpatient record does not automatically overwrite registered weight, adjust a dose or infer a change in condition. Recording a dispense does not document a bedside administration.
- A visit order stays in the linked visit. Use the links in the inpatient record for that order. The independent inpatient Diagnostics tab continues to support ward orders. Avoid entering the same order twice.
- A normal discharge and an exceptional departure have different rules. The existing veterinarian-only transfer, against-advice and deceased pathways retain unresolved work.

## Evaluation limits

This release supports in-app staff actions and private booking codes. It has no external SMS, WhatsApp, email, pharmacy, laboratory analyser or imaging connection. It does not provide automated drug interactions, dose recommendations, identity proofing, certified electronic signatures or country-specific regulatory approval. A clinic needs to validate its workflows, permissions, patient safety procedures and recovery plan before real use.

For developers, see [API contract](API_CONTRACT.md), [error codes](ERROR_CODES.md) and [release checks](RELEASE_CHECKS.md). The restricted-role SQL tests, API integration suite and Chromium tests use fictional data.

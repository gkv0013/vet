# Operations update checks

See [Operations](OPERATIONS.md#reproduce-the-checks) for current test scope. The [Docker verification run](https://github.com/gkv0013/vet/actions/runs/49140365038) at `280bec0` passed 16 Rust tests, 26 Angular tests, 36 API checks and 12 Chromium journeys, including all 60 register forms. The run also exercised the database under a restricted role and restored a fresh backup. Check the [workflow for the current commit](https://github.com/gkv0013/vet/actions) for subsequent changes and [release checks](RELEASE_CHECKS.md) for remaining deployment requirements. The following report is historical evidence for the original version.

# Veterinary Workspace v0.1 — implementation and test report

**Release date:** 13 December 2026 (Asia/Kolkata).  
**Status:** Runnable local evaluation release with fictional data.  
**Stack:** Angular 22.3.3; Rust 1.100.1 / Axum / Tokio / SQLx; PostgreSQL 17.12; Node.js 24.24.0.  
**Browser used:** Chromium 156.0.8078.129 headless shell through Python Playwright.

## What was built

The app has real cookie-session authentication, owner and animal registration, admissions, a live inpatient whiteboard, clinician-assigned condition, repeated care schedules and actual outcomes, manual diagnostic order/report/review/communication, UUID-bound accepted handover, preparation and actual departure, continuing care, audit, attention queue and shift summary.

All 60 identified module registers are present, with 607 tailored fields in 12 areas. Each register supports persisted create/read/edit with server-side schema validation, tenant isolation, permissions, version checks and audit. The browser tests exercised every form and every field. These records document the wider workflows; they do not implement the specialist engines or external side effects described below. Seven catalog areas also have dedicated core workflows.

## Observed verification results

| Gate | Result | Scope |
| --- | --- | --- |
| Rust domain tests | 7 passed | Clinical state, version, outcome, recurrence and schema rules. |
| Rust formatting / Clippy / binary build | Passed | fmt --check; warnings denied; API, migrator and worker build. |
| Angular unit tests | 18 passed | Session/CSRF/retry handling, clinical independence and time-zone conversion. |
| Angular production build | Passed | Production assets rendered under the configured strict script CSP. |
| Real HTTP integration | 28 passed; 1 optional check skipped | 136 subtests; all 60 module schemas exercised. Optional psycopg check replaced by separate direct psql tests. |
| Direct PostgreSQL security | 12 passed | Non-bypass role; forced RLS; transaction context; cross-tenant FK; immutable audit/care/history. |
| Reliability / security | 5 passed | Same-name staff UUIDs; concurrent retries; Origin/cache headers; tenant-filtered SSE and reconnect. |
| Real browser journeys | 8 passed | Full clinical journey; CSS; filters; keyboard/mobile/RTL; outage; tenant switch; live updates; escaped text; module forms. |
| Module form coverage | 60 of 60; 607 fields | UI create, persisted reload, edit to version 2 and reload. Unicode and local/UTC time round trips. |
| Database / API restart | 1 passed | Before/after hashes match for owners, animals, census and continuing care. |
| Internal worker processing | 3 passed | Two workers; durable committed events; one processing attempt per fixture; restart does not repeat. |
| Actual backup and restore | 6 passed | Custom-format dump; isolated restore; counts/config/policies/triggers match; restored isolation; safe cleanup. |
| Packaging configuration | Static checks passed | Compose/YAML and shell syntax; official Rust image manifest verified. Docker and remote CI were not executed. |

The 136 API subtests and 60 browser module iterations are nested coverage, not additional independent production certifications. The optional psycopg test was skipped because that Python package was unavailable; 12 separate psql-based checks verified the database directly with the restricted runtime role. No remaining failed test is represented as passed.

The API suite lists same-display-name staff authorization as a separate fixture requirement. The reliability suite supplied that privileged fixture and passed the UUID authorization check.

Browser module duration: 57.688 seconds. Automated test durations are local execution observations, not throughput benchmarks or recovery service-level guarantees. The browser harness confirms UI mutation HTTP status and reads committed records through authenticated GET, then verifies visible fields and reopens saved forms. This avoids browser protocol response-buffer loss without repeating any mutation or waiving an assertion.

## Dedicated clinical workflow and invariants

1. Register an owner and animal, then admit. Every active stay remains on the census even without an assigned clinician, bed or treatment plan. New stays begin as Not assessed.
2. A veterinarian records clinical condition with author, time and rationale. Completing a care task does not change that condition.
3. Care orders produce bounded explicit occurrences. Actual outcomes preserve scheduled time, actual time, entry time, performer and reason for exceptions. Replays cannot create a duplicate intended event; factual outcomes cannot be silently overwritten.
4. Diagnostic receipt, veterinarian review and communication are distinct. Review/communication history retains the original report.
5. Handover acceptance belongs to the designated staff UUID, including when two staff have the same display name. A replacement note requires renewed acceptance; prior snapshots remain in the audit.
6. Preparation does not equal departure. Routine departure enforces readiness and overdue-care gates. A veterinarian can record transfer, departure against advice or death with a reason, retaining outstanding work.
7. Pending results and scheduled work remain visible after departure. Inpatient completion recorded later must use its factual time before departure; communication/other follow-up can occur after departure.
8. Failed or stale updates show errors. A failed refresh leaves an explicitly stale snapshot. Live notifications cause authoritative re-fetches; they are not an offline write or durable event-replay mechanism.

## Defects found and corrected during validation

- Preserved the original diagnostic report when later review notes are added; protected care and history at the database level.
- Replaced display-name-only handover authorization with stable recipient UUIDs.
- Serialized care outcomes and departure through admission-first locking.
- Preserved sub-second actual time for immediate post-admission care instead of rounding before the admission instant.
- Validated birth dates against the authenticated clinic's calendar date, so newborns entered after local midnight are not rejected while the server is on the prior UTC date.
- Disabled Angular critical-CSS inlining that depended on a CSP-blocked inline onload handler; retained the strict script policy.
- Fixed dialog focus restoration, mobile navigation focus behavior and explicit accessible names for selects.
- Ensured SSE receives no-store instead of its framework default cache header.
- Hid nursing procedure-order choices and post-departure handover mutations that the server does not permit.
- Kept database initialization secrets out of command-line arguments and pinned the verified Rust builder manifest.

## Regional scope

The India demonstration uses INR and Asia/Kolkata. The second tenant uses AE, AED and Asia/Dubai. Time input converts using the clinic time zone and rejects ambiguous/nonexistent DST times instead of guessing. Arabic text was saved and reloaded through all relevant free-text forms; mobile and desktop RTL presentation were checked. The interface remains English, and RTL preview is not a verified Arabic translation.

India, UAE, Saudi Arabia and other countries need their own validated professional, fiscal, medicine, documentation and data-processing configurations. This release makes no worldwide compliance claim and includes no universal clinical thresholds, dosing recommendations, vaccine schedules, tax rates or withdrawal intervals.

## Meaning of the wider module registers

Appointments, consultation notes, prescriptions, surgery, anesthesia, dentistry, inventory, billing, insurance, owner portal, specialty services and governance are all discoverable with specific saved forms. A documented state does not perform a regulated or external action. In particular, generic users/permissions records do not create accounts; payment records do not charge or settle; invoice records do not issue fiscal documents; medicine records do not authorize a prescription; stock records do not post a ledger; platform-operation records do not execute backups.

The worker processes internal outbox bookkeeping only. Actual external labs, imaging, WhatsApp/email/SMS, video, card payments, insurers, government services and AI models are disconnected. No real messages, payments, prescriptions or tax submissions were performed.

## Current paging behavior and remaining bounds

The results above describe the earlier evaluation. Use the verification run for each new commit to check its actual test results.

| Surface | Current bound / behavior |
| --- | --- |
| IP census | The client assembles paged admissions and checks distinct IDs and total before publishing a census |
| Continuing care | Paged with an explicit continuation and change warning |
| Owners, animals, each module register | Server paging and filtering with a stable ID tie-breaker. Legacy array reads retain their limits |
| Audit feed | Paged history searchable by record, actor and request ID. Legacy reads return 500 events |
| Care occurrences | Up to 2,000 per admission; 1–48 occurrences per schedule request |
| Request / generic document | Request body 64 KiB; generic data 50 KB; title 200 characters; text fields 10,000 characters |
| Accounts and deployment | Seeded demo roles and two tenants; no production provisioning UI, branch policy engine or external identity adapter |
| Browser verification | Chromium headless shell; 390/768/1440 px checks. No claim of Safari/Firefox/native mobile certification or complete WCAG conformance |
| Load / availability | No 100,000-user benchmark, multi-region failover drill, penetration test or clinical validation |

## Remaining release work

| Work | Gate | Required completion |
| --- | --- | --- |
| Clinical review and usability | Before clinical use | Veterinarians and nurses validate terminology, workflows, species-specific protocols and real shift conditions. |
| Authoritative outpatient clinical records | Product engineering | Consultation signing, addenda, structured examinations and longitudinal problem management require dedicated domain workflows. |
| Medication / pharmacy engine | Product engineering + local review | Prescriptions, dose/unit/weight review, dispensing, witnessed controlled registers and stock effects need dedicated implementations. |
| Finance and fiscal engine | Product engineering + local interfaces | Invoice/credit ledgers, allocations, settlement, refunds, tax calculations and fiscal submissions are not executed by the record registers. |
| Stock and procurement ledgers | Product engineering | Batch movements, inventory valuation, receiving, reservations, conversions, recalls and reconciliation need authoritative commands. |
| Owner access and self-service | Product engineering | Separate owner authentication and relationship authorization, bookings, documents and payments. |
| Production identity and staff provisioning | Before hosted rollout | OIDC/SSO, MFA, onboarding, revocation, credential verification and branch-level permissions. |
| Languages and accessibility | Before regional rollout | Reviewed Arabic/Indian-language content, printed documents and representative assistive-technology testing. |
| India implementation | Before India launch | Validate actual state/country workflows, professional rules, tax/financial interfaces, records and processing requirements. |
| UAE / Saudi / other Arab markets | Before each country launch | Treat every country separately; validate professional and fiscal interfaces, official documents, language and processing requirements. |
| Diagnostic / device adapters | Integration validation | Real analyzer, LIS, PACS, barcode, label printer and monitoring-device integration. |
| Messaging / payments / insurance | Integration validation | Connect provider sandboxes; prove consent, delivery/settlement states, idempotency and reconciliation. |
| Farm / food-chain / equine / exotic depth | Specialist validation | Dedicated herd snapshots, withdrawal evidence, competition context, custody and species-specific workflows. |
| Offline and field synchronization | Product engineering | Encrypted device drafts, sync/conflict handling and duplicate clinical-event protection; not supplied by periodic online refresh. |
| Attachments and document generation | Product engineering | Authorized object storage, malware controls, durable links, retention and signed/printed forms. |
| Production operations | Before hosted rollout | HTTPS, key/secret management, monitoring, alerts, backup schedule, recovery objectives and representative load tests. |
| Container / remote CI validation | Deployment verification | Run the supplied Compose stack and CI on the target host; no Docker daemon was available here. |

## Reproducing and reviewing the work

Start with README.md and the supplied setup script. Source, locked dependencies, migration scripts, tests, Dockerfiles, Compose and CI configuration are included. Actual container execution and remote CI are explicitly unverified; native compilation, HTTP, database, browser, worker, restart and restore tests were run here.

Machine-readable final evidence is copied under docs/evidence. Private passwords, session cookies, database dumps, dependencies and local runtime data are excluded from the source archive. Screenshots contain fictional demonstration/test records only.

The app is ready for local evaluation and further implementation. Production clinical use requires the remaining clinical, country, identity, integration and operational gates above.

# Veterinary platform module coverage

The [branch workflow guide](CLINIC_RELEASE.md) covers additions through migration 0041. All 59 supplementary registers have explicit actions or internal decisions. Appointments use the booking workflow. Saving a document alone does not post financial, clinical or stock transactions. See the [transaction map](REGISTER_TRANSACTIONS.md) for the action attached to each register.

Migrations 0035–0041 connect [visits and inpatient care](BRANCH_CARE.md), [multi-line procurement](PURCHASE_ORDERS.md), [settlements](SETTLEMENTS.md), [online booking and video](ONLINE_ACCESS.md), [diagnostic review](DIAGNOSTICS.md) and [portal payments](HOSTED_CHECKOUT.md). [Encrypted device drafts](OFFLINE_DRAFTS.md) require manual review and submission. [Outbound delivery](OUTBOUND.md) requires a configured worker.

**Catalog baseline: 13 December 2026.**

This catalog contains **60 modules, 607 tailored fields and 12 functional groups**, mapped to every **F01–F50** workflow in the Global Veterinary App Blueprint. It is a coverage and implementation contract, not a statement that all listed workflows are clinically validated or production complete.

## Cross-module workflows

[Clinic operations](CLINIC_OPERATIONS.md) adds branch-scoped checkout, membership use, purchasing, bins, account imports, payroll, chart forms, owner decisions and booking intake across the original catalog. Source selection, exclusion and settlement remain explicit actions. See the guide for the integration and verification limits.

## Register actions

Migration 0025 adds [explicit transactions and decision queues](REGISTER_TRANSACTIONS.md) to every supplementary register. The original inventory below describes the design baseline. Use the workflow map for current actions, reference requirements and limits. The document editor never dispatches an operational command from its status field.

## Current operational scope

The [delivery guide](DELIVERY_STATUS.md) describes migrations 0021 through 0029 and the limits of the branch, owner, pharmacy, laboratory, staff, finance and video workflows. Use the catalog below for register coverage. A register entry alone cannot trigger operational actions.

## Operations desk

Migration 0018 adds a separate permission-aware [operations desk](OPERATIONS_DESK.md) at `/desk`. It uses existing invoices, tariffs, commissions, lots and signed clinical workflows. It supports split receipts, costing, trial balance, cash counts, country review evidence, staff provisioning and isolated test exchanges. The 60 documentation registers retain their original meaning. A stored evidence reference or successful offline exchange does not demonstrate provider acceptance.

## Hospital workflows

[Phase 2](PHASE_2.md) adds owner booking for existing animals, consent-based reminder queues, structured consultation notes with signed addenda, specimen recollection, report communication, reviewed prescription fulfilment, visit-linked admissions and an inpatient observation history. Visit diagnostics remain in Continuing care after departure until resolved. Historical register entries and standalone ward orders remain independent.

## Connected visits

Migration 0012 links a checked-in appointment to its queue token and a role-filtered workspace. Its ten destinations are queue, consultation, lab, imaging, results, prescriptions, dispensing, charges, invoices and receipts. Each uses the existing operational form. A linked encounter appears on the patient chart and can be reviewed without creating a second consultation register entry. Historical standalone work remains separate. Inpatient stays retain their existing admission identity.

## Clinic navigation

The sidebar groups pages by the work a team performs. Each module has a landing page, each submodule opens its first page and tabs link to the remaining pages. The administrator directory contains 27 modules, 55 submodules and 159 pages including 63 operational pages. See the [operations guide](OPERATIONS.md) for workflow actions and limitations.

| Module | Submodules |
| --- | --- |
| Masters | Practice setup · Animals & wards · Clinical lists · Services & diagnostics · Products & suppliers · Billing setup |
| Reception | Registration · Appointments · Registration records |
| Clinical EMR | Consultations · Treatment planning · Continuing care |
| Inpatient | Ward · Care records · Handover & discharge |
| Surgery | Operating theatre · Dental care |
| Diagnostics | Investigations · Results |
| Pharmacy | Prescribing & supply · Medication records |
| Inventory | Products & purchasing · Stock control |
| Billing | Billing desk · Coverage |
| Specialty care | Long-term care · Field services · Rescue & wildlife |
| Client services | Communication · Additional services |
| Operations | Staff & facilities · Quality & reports |
| Administration | Workspace setup · Audit & privacy · Platform |
| Clinic setup | Locations & policy · Patient administration |
| Doctor scheduling | Doctor availability · Reception desk |
| Tariff management | Rates & quotations |
| Cashier | Collections |
| Insurance & plans | Coverage |
| Commissions | Provider earnings |
| Finance & reports | Accounts, Reconciliation |
| Staff & payroll | Staff & payroll |
| Purchasing | Procurement |
| Pharmacy fulfilment | Stock ledger |
| Clinical services | Orders & treatment · Diagnostics |
| Animal programmes | Prevention & support · Field & facilities · Life events |
| Owner services | Client contact |
| Data exchange | Integrations |

The Angular menu in `frontend/src/app/clinic-menu.ts` resolves register IDs against the authenticated catalog. The original register groups below still govern permissions. Menu placement does not grant write access or change tenant scope. Existing register links retain their `/modules?module=<id>` format. Module landing pages use `/modules?area=<id>`.

## Clinic masters

The Masters module provides 26 reusable lists in six submodules. It is separate from the 12 functional groups used for register permissions.

| Submodule | Lists |
| --- | --- |
| Practice setup | Departments · Specialties · Locations · Designations |
| Animals & wards | Species · Breeds · Wards · Kennels & beds |
| Clinical lists | Chief complaints · Diagnoses · Vital signs · Procedures · Vaccines |
| Services & diagnostics | Services · Lab tests · Specimen types · Laboratories |
| Products & suppliers | Products · Medicines · Units of measure · Suppliers · Manufacturers |
| Billing setup | Service tariffs · Tax rates · Discounts · Payers |

Administrators can search, create, edit, deactivate and restore entries. Staff see active entries. Specialties belong to departments, breeds to species, kennels to wards, and tariffs to services. Deactivate or reassign active children before deactivating their parent. At least one species must remain active.

Animal registration uses active species and offers matching breeds. Admission and assignment suggest wards and corresponding kennels. Diagnostic entry suggests lab tests. Selected free-text fields in the registers offer relevant choices such as services, products, medicines and units. Users can still enter free text where supported. Fixed register choices continue to follow the register schema. Saved values remain snapshots.

The other lists provide reference data for the clinic. Tariffs and rates do not calculate invoices or taxes. Departments and designations do not grant privileges. Kennel setup does not determine occupancy.

## Register catalog

The executable catalog is `module-catalog.json`. The shared API behavior is defined in `API_CONTRACT.md`. The original product baseline is `Global_Veterinary_App_Blueprint.md`, research dated 13 December 2026. The Rust architecture supersedes the earlier .NET implementation selection.

## Clinic desk and patient context

The Today schedule reads appointment records and supports booking, walk-in registration and check-in. Consultations, prevention and other registers retain the existing documentation rules. Patient, owner and staff fields use clinic lookups. Branch defaults to the current demo clinic. References to external orders, products, locations and other systems can still require manual entry. The patient timeline includes admissions, departures, recorded care outcomes and updated patient-linked register entries. Open the inpatient record for full clinical detail.

## 1. What coverage means

Every listed module has a discoverable name, a purpose, tailored record fields, descriptive workflow states and an action labeled **Add … record**. Generic module records document work; their state field does not itself execute or authorize the described clinical, financial, regulatory or administrative operation.

| Evidence level | Required evidence | What it permits us to claim |
| --- | --- | --- |
| Catalogued | Module schema, purpose, state vocabulary and flow mapping exist | The capability has an explicit place in the product plan |
| Register implemented | Persisted, tenant-scoped records; schema validation; role controls; version checks; audit; working UI | Users can manage documentation for that capability |
| Dedicated workflow implemented | Domain commands enforce the relevant state transitions, relations, permissions and side effects | The named workflow can be executed within the tested scope |
| Integration verified | Real provider sandbox/acceptance evidence, idempotency and reconciliation tests | The named external connection works in the verified environment |
| Clinically / locally validated | Qualified clinical review, jurisdiction-specific review and representative pilot evidence | The reviewed scope is eligible for launch, subject to operational gates |

A form that stores an invoice number is not an invoice engine. An administration register entry is not proof that a medication was prescribed, supplied or given. A backup case record is not a database backup. No status change in the generic record editor may silently perform those actions.

## 2. Module inventory

The table records the build target, not a test result. The release test report must state what actually passed. Modules overlapping core screens should link to the dedicated screen, or clearly identify their generic records as supplementary documentation.

| Module ID | Module | Functional group | Fields | Implementation target |
| --- | --- | --- | ---: | --- |
| `clients` | Clients and authority | Access and identity | 8 | Dedicated core workflow plus supplementary register |
| `patients` | Animal registry | Access and identity | 10 | Dedicated core workflow plus supplementary register |
| `animal_groups` | Animal groups and premises | Access and identity | 8 | Typed workflow register; dedicated operations subject to release evidence |
| `appointments` | Appointments and resources | Access and identity | 9 | Typed workflow register; dedicated operations subject to release evidence |
| `waitlist` | Waitlist and cancellation recovery | Access and identity | 8 | Typed workflow register; dedicated operations subject to release evidence |
| `intake` | Previsit intake | Access and identity | 9 | Typed workflow register; dedicated operations subject to release evidence |
| `triage` | Emergency and clinical triage | Clinical care | 9 | Typed workflow register; dedicated operations subject to release evidence |
| `consultations` | Consultations and clinical notes | Clinical care | 9 | Typed workflow register; dedicated operations subject to release evidence |
| `problems` | Problem list and diagnoses | Clinical care | 9 | Typed workflow register; dedicated operations subject to release evidence |
| `observations` | Vitals and nursing observations | Clinical care | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `care_plans` | Care plans and order sets | Clinical care | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `consents` | Consent and informed decisions | Clinical care | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `inpatient_admissions` | Inpatient census and whiteboard | Hospital care | 11 | Dedicated core workflow plus supplementary register |
| `inpatient_care` | Timed treatment sheet | Hospital care | 11 | Dedicated core workflow plus supplementary register |
| `handovers` | Rounds and shift handover | Hospital care | 10 | Dedicated core workflow plus supplementary register |
| `discharges` | Discharge and continuity | Hospital care | 11 | Dedicated core workflow plus supplementary register |
| `surgery` | Surgery and procedures | Hospital care | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `anesthesia` | Anesthesia and recovery monitoring | Hospital care | 11 | Typed workflow register; dedicated operations subject to release evidence |
| `dentistry` | Dentistry and dental charting | Hospital care | 11 | Typed workflow register; dedicated operations subject to release evidence |
| `laboratory` | Laboratory orders and specimens | Diagnostics | 12 | Typed workflow register; dedicated operations subject to release evidence |
| `result_reviews` | Results review and communication | Diagnostics | 11 | Dedicated core workflow plus supplementary register |
| `imaging` | Imaging and interpretation | Diagnostics | 11 | Typed workflow register; dedicated operations subject to release evidence |
| `referrals` | Referral and external care | Clinical care | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `prescriptions` | Prescriptions and repeat requests | Medicines | 12 | Typed workflow register; dedicated operations subject to release evidence |
| `dispensing` | Dispensing and medicine pickup | Medicines | 11 | Typed workflow register; dedicated operations subject to release evidence |
| `medication_administrations` | Medication administration | Medicines | 12 | Typed workflow register; dedicated operations subject to release evidence |
| `controlled_drugs` | Controlled medicine register | Medicines | 12 | Typed workflow register; dedicated operations subject to release evidence |
| `preventive_care` | Vaccination and prevention | Clinical care | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `chronic_specialty_care` | Chronic and specialty episodes | Specialty care | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `telehealth` | Teletriage and remote follow-up | Access and identity | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `travel_certificates` | Travel and health certification | Regional services | 11 | Typed workflow register; dedicated operations subject to release evidence |
| `end_of_life` | Palliative care and aftercare | Clinical care | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `infection_control` | Infection control and isolation | Hospital care | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `farm_health` | Farm and production health | Specialty care | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `food_chain_restrictions` | Food-chain and withdrawal tracking | Specialty care | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `equine_field_care` | Equine and mobile field care | Specialty care | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `shelters` | Shelter, rescue and foster care | Specialty care | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `exotic_wildlife_aquatic` | Exotic, wildlife, zoo and aquatic care | Specialty care | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `reproduction` | Reproduction and neonatal care | Specialty care | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `rehabilitation_behavior_nutrition` | Rehabilitation, behavior and nutrition | Specialty care | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `inventory` | Product catalog and stock batches | Stock and procurement | 11 | Typed workflow register; dedicated operations subject to release evidence |
| `purchasing` | Purchasing, receipts and suppliers | Stock and procurement | 9 | Typed workflow register; dedicated operations subject to release evidence |
| `stock_movements` | Stock movement and reconciliation | Stock and procurement | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `stock_recalls` | Expiry, recalls and cold chain | Stock and procurement | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `estimates` | Estimates and financial approval | Finance | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `invoices` | Invoices, credits and fiscal documents | Finance | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `payments` | Payments, deposits and daily close | Finance | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `insurance` | Insurance and sponsored care | Finance | 11 | Typed workflow register; dedicated operations subject to release evidence |
| `wellness_plans` | Wellness plans and entitlements | Finance | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `communications` | Messages, recalls and callbacks | Client services | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `owner_portal` | Owner portal and shared access | Client services | 9 | Typed workflow register; dedicated operations subject to release evidence |
| `boarding_grooming_retail` | Boarding, grooming and retail | Client services | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `resources_staffing` | Staffing, facilities and equipment | Practice operations | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `quality_incidents` | Incidents, complaints and welfare | Practice operations | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `reports_quality` | Reporting, workload and outcomes | Practice operations | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `configuration_jurisdictions` | Practice and country configuration | Platform and governance | 11 | Typed workflow register; dedicated operations subject to release evidence |
| `users_permissions` | Users, roles and credentials | Platform and governance | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `integrations_sync` | Integrations, jobs and field sync | Platform and governance | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `records_privacy_documents` | Documents, privacy and record sharing | Platform and governance | 10 | Typed workflow register; dedicated operations subject to release evidence |
| `platform_operations` | Onboarding, audit and recovery | Platform and governance | 10 | Typed workflow register; dedicated operations subject to release evidence |

## 3. Original workflow coverage

Every original flow has at least one owning module. Several flows span modules deliberately; a single generic status must not replace their separate lifecycles.

| Flow | Original workflow | Owning / collaborating modules |
| --- | --- | --- |
| F01 | Practice setup and permission design | `configuration_jurisdictions`, `users_permissions`, `resources_staffing` |
| F02 | Data migration and clinic onboarding | `platform_operations`, `clients`, `patients`, `inventory` |
| F03 | Clients, carers, consent authority and payers | `clients`, `consents`, `owner_portal` |
| F04 | Animal identity and longitudinal record | `patients`, `problems`, `observations` |
| F05 | Booking, resources, cancellations and waitlists | `appointments`, `waitlist`, `resources_staffing` |
| F06 | Previsit intake and preparation | `intake`, `communications` |
| F07 | Arrival, clinical triage and nursing intake | `triage`, `observations`, `appointments` |
| F08 | Consultation, problem list and care planning | `consultations`, `problems`, `care_plans` |
| F09 | Estimates, informed choices and consent | `estimates`, `consents` |
| F10 | Laboratory orders and sample tracking | `laboratory` |
| F11 | Results review, communication and follow-through | `result_reviews`, `communications`, `handovers` |
| F12 | Imaging and external interpretation | `imaging`, `result_reviews` |
| F13 | Prescription, dispensing and administration | `prescriptions`, `dispensing`, `medication_administrations`, `controlled_drugs`, `stock_movements` |
| F14 | Repeat prescriptions and medication pickup | `prescriptions`, `dispensing`, `communications` |
| F15 | Vaccination and preventive care | `preventive_care`, `medication_administrations`, `communications` |
| F16 | Chronic disease and specialty care episodes | `chronic_specialty_care`, `care_plans` |
| F17 | Surgery, anesthesia and recovery | `surgery`, `anesthesia`, `inpatient_care`, `handovers`, `discharges` |
| F18 | Dentistry and treatment changes | `dentistry`, `anesthesia`, `consents` |
| F19 | Emergency presentation and transfer | `triage`, `inpatient_admissions`, `referrals` |
| F20 | Hospital admission and timed nursing care | `inpatient_admissions`, `inpatient_care`, `observations`, `medication_administrations` |
| F21 | Rounds, shift handover and absence coverage | `handovers`, `users_permissions`, `resources_staffing` |
| F22 | Discharge, checkout and return precautions | `discharges`, `prescriptions`, `dispensing`, `result_reviews`, `communications` |
| F23 | Referral, second opinion and return care | `referrals`, `records_privacy_documents` |
| F24 | Teletriage, remote consultation and follow-up | `telehealth`, `configuration_jurisdictions` |
| F25 | Travel, microchips and health certification | `travel_certificates`, `patients`, `preventive_care` |
| F26 | Palliative care, euthanasia, death and aftercare | `end_of_life`, `patients`, `communications` |
| F27 | Infection precautions, isolation and public-health escalation | `infection_control`, `resources_staffing`, `quality_incidents` |
| F28 | Farm, herd/flock care and food-chain restrictions | `farm_health`, `animal_groups`, `food_chain_restrictions` |
| F29 | Equine and mobile field visits | `equine_field_care`, `inventory`, `medication_administrations`, `integrations_sync` |
| F30 | Shelter, rescue, foster and adoption | `shelters`, `animal_groups`, `clients`, `owner_portal` |
| F31 | Exotic, wildlife, zoo and aquatic specialist care | `exotic_wildlife_aquatic`, `care_plans` |
| F32 | Reproduction, breeding and neonatal episodes | `reproduction`, `patients` |
| F33 | Rehabilitation, nutrition and behavioral care | `rehabilitation_behavior_nutrition`, `care_plans` |
| F34 | Purchasing and goods receipt | `purchasing`, `inventory`, `stock_movements`, `invoices`, `payments` |
| F35 | Stock usage, transfers and reconciliation | `stock_movements`, `controlled_drugs`, `dispensing`, `medication_administrations` |
| F36 | Expiry, product recall and cold-chain exceptions | `stock_recalls`, `inventory`, `medication_administrations`, `dispensing`, `communications` |
| F37 | Invoices, tax documents and adjustments | `invoices`, `estimates`, `configuration_jurisdictions` |
| F38 | Deposits, payments, refunds and receivables | `payments`, `invoices` |
| F39 | Pet insurance and sponsored-care claims | `insurance`, `records_privacy_documents` |
| F40 | Wellness plans and subscriptions | `wellness_plans`, `payments`, `invoices` |
| F41 | Messages, callbacks and preventive recalls | `communications`, `owner_portal` |
| F42 | Multi-branch care and organization controls | `configuration_jurisdictions`, `users_permissions`, `integrations_sync` |
| F43 | Boarding, grooming and retail | `boarding_grooming_retail`, `resources_staffing`, `invoices` |
| F44 | Daily financial close and operational exceptions | `payments`, `invoices`, `stock_movements`, `reports_quality`, `platform_operations` |
| F45 | Record access, sharing, ownership changes and privacy requests | `records_privacy_documents`, `clients`, `owner_portal` |
| F46 | Outage, field capture and synchronization | `integrations_sync`, `platform_operations` |
| F47 | Adverse events, incidents, complaints and welfare concerns | `quality_incidents` |
| F48 | Staffing, facilities and equipment readiness | `resources_staffing`, `users_permissions` |
| F49 | Platform support, access and recovery | `platform_operations`, `users_permissions`, `configuration_jurisdictions` |
| F50 | Clinical quality, workload and outcome improvement | `reports_quality`, `quality_incidents`, `care_plans` |

## 4. Mandatory domain boundaries

1. **Tenant authority comes from the authenticated server context.** Body fields, query strings and register data cannot grant tenant, branch or professional permissions. Enforce isolation across rows, jobs, files, exports, live updates and future AI retrieval.
2. **Record schemas are an allowlist.** Validate module IDs, states, field keys, types, required values and select options on the server. Treat free text, documents, names, external payloads and configuration descriptions as data, never executable instructions.
3. **Canonical identity has one owner.** Core owner/animal endpoints create real registry entities. A supplementary `patients` or `clients` record does not create a second canonical animal or silently merge identities.
4. **Roles do not substitute for credentials.** Administrative access alone must not confer authority to assess condition, prescribe, sign clinical content, authorize anesthesia or approve medical discharge.
5. **Clinical and financial consent are distinct.** Verify who may consent, who may collect and who pays; preserve partial approval, declined work, consent version and material plan changes.
6. **Actual care is separate from its proposals and charges.** Estimates, consent, orders, performed procedures, dispenses, administrations, stock effects and invoices are different records. Financial failure or a credit must not erase care that occurred.
7. **Every active admission is visible.** Missing treatment plans, unassigned teams, unpaid balances or absent scheduled tasks must not remove an admitted animal from the inpatient census. Display unknown/unassessed states explicitly.
8. **Occupancy is transactional.** Prevent unsupported simultaneous active admissions for an animal and conflicting active occupancy of the same branch/ward/bed. A pending bed may be explicitly blank. Transfers and departures change occupancy through dedicated commands.
9. **Clinical condition, task timing and stay stage are independent.** Completing a task does not make an animal stable. An overdue task is not a diagnosis. Discharge preparation is not departure.
10. **Clinical condition requires attributable assessment.** Retain clinician, time and rationale. Missing or stale assessment is not a normal finding. This catalog supplies no universal triage, vital-sign or dosing thresholds.
11. **Orders create occurrences; actual events preserve history.** Record scheduled time, actual performed time, entry time, performer and exception reason. Prospective order changes do not rewrite completed administrations. PRN orders do not become overdue simply because time passes.
12. **Important state transitions use domain commands.** Signing, prescribing, supplying, administering, accepting handover, posting stock, issuing fiscal documents, confirming payment, granting access and changing retention cannot be executed through unrestricted generic record updates.
13. **Factual records are corrected transparently.** Preserve signed content and actual care, using attributable addenda or compensating records. Do not unrecord a real clinical event merely to adjust its charge or stock mapping.
14. **Retries have one intended effect.** Scope idempotency to tenant, operation and key, verify the request fingerprint, and return the original outcome. Stock and financial effects reference a stable source event. Database changes and durable outgoing work commit together where appropriate.
15. **External success needs external evidence.** Sent, delivered, accepted, settled and officially endorsed have distinct meanings. A timeout is an unknown outcome until reconciled. A register state cannot prove an external payment, lab delivery, fiscal clearance or certificate endorsement.
16. **Results remain owned after discharge.** Keep ordered/collected/resulted/reviewed/communicated states distinct. Corrected reports preserve originals and reopen review. Assign absence coverage and accepted follow-up without falsely closing future monitoring.
17. **Handover requires acceptance.** Preparing or sending a note does not transfer responsibility. Capture outgoing and incoming staff, the versioned snapshot and explicit acceptance.
18. **Medical readiness, instructions and departure are separate.** Record actual departure through its dedicated command. Pending results and follow-up remain discoverable after the patient leaves. Financial settlement must not be mistaken for clinical readiness.
19. **Medicine safety is professionally governed.** Product, concentration, units, dated weight, species, route, prescribed quantity, dispensed quantity and actual administration are distinguishable. The register provides no automatic dosing or treatment recommendation.
20. **Food-chain restrictions require a reviewed basis.** Preserve actual administration and membership-at-treatment evidence, affected products, authoritative withdrawal basis and release authority. No default interval is assumed; permanent restrictions are possible.
21. **Queued communications recheck current facts.** Revalidate animal death status, current recipient authority, communication consent and plan before sending. Suppress inappropriate recalls without deleting retained history or other household animals.
22. **Country, language and hosting are separate settings.** Version effective-dated country/state rules and preserve the version used for historical actions. A language selector, hosting location or country record does not certify compliance.
23. **Operational records cannot fabricate operational evidence.** Audit entries are server-generated and read-only to users. A backup or restore record needs actual execution logs and reconciliation. The generic `platform_operations` module is a case register.
24. **Offline work has declared limits.** A saved draft is distinct from a server-accepted clinical event. Show stale/sync states and reconcile conflicts; do not blindly merge duplicate medicine administrations or overwrite signed records.
25. **One system owns each ledger.** If accounting, procurement or stock connects to Odoo or another system, define the authoritative writer, unique source references and reconciliation. Both sides must not independently create the same effect.
26. **AI remains optional and reviewable.** No inferred normal findings, automatic signing, autonomous prescribing, automatic consent or clinical execution. Preserve source provenance and the clinician's decision.

## 5. Specialist and supporting sub-capabilities

The following are explicitly retained in the product scope, even where they are grouped rather than represented by another top-level navigation item. Each needs dedicated implementation and validation before its operational capability is claimed.

| Sub-capability | Owning modules | Required validation or integration |
| --- | --- | --- |
| Emergency stabilization, urgent transfer and receiving-team acceptance | `triage`, `referrals`, `inpatient_admissions`, `handovers` | Clinical protocols, professional permissions and service coverage |
| ICU monitoring, nutrition/output charts and intervention schedules | `inpatient_care`, `observations`, `care_plans` | Species-appropriate charts, actual-time capture, escalation and downtime tests |
| Blood products / transfusion tracking | `chronic_specialty_care`, `medication_administrations`, `inventory`, `quality_incidents` | Specialist protocols, compatibility documentation, batch traceability and adverse-event workflow |
| Oncology, chemotherapy and hazardous-drug handling | `chronic_specialty_care`, `prescriptions`, `controlled_drugs`, `inventory`, `quality_incidents` | Specialist protocol approval, dose review, preparation/handling and incident controls |
| Cardiology, dermatology, neurology, ophthalmology and orthopedics | `chronic_specialty_care`, `laboratory`, `imaging`, `care_plans` | Specialty templates, terminology and outcome measures; diagnostic work belongs to laboratory/imaging modules |
| Dental tooth charts and advanced imaging | `dentistry`, `imaging`, `anesthesia` | Correct species numbering, consent changes, imaging/PACS and recovery validation |
| Reproduction, semen services, pregnancy and neonates | `reproduction`, `patients`, `laboratory`, `care_plans` | Species-specific episode templates, custody/identity and clinical review |
| Behavior, rehabilitation, physiotherapy, nutrition and weight management | `rehabilitation_behavior_nutrition` | Qualified practitioner plans, validated measures and safe home instructions |
| Wildlife rescue/release, zoo collections and aquatic populations | `exotic_wildlife_aquatic`, `animal_groups`, `food_chain_restrictions` | Legal custody/permits, taxonomy, husbandry and specialist protocols |
| Farm biosecurity, mortality and herd-production context | `farm_health`, `animal_groups`, `infection_control` | Farm/premises identifiers, group snapshots, reporting and production-system rules |
| Equine passports, competition context and ambulatory stock | `equine_field_care`, `food_chain_restrictions`, `inventory` | Maintained specialist references, field connectivity and local medicine rules |
| Shelter foster, adoption, reclaim and population programs | `shelters`, `clients`, `animal_groups`, `owner_portal` | Custody/hold rules, identity continuity and appropriate record-sharing |
| Pharmacy returns, wastage and witnessed controlled registers | `dispensing`, `controlled_drugs`, `stock_movements` | Local permissions, stock-unit conversions, witnesses and corrections |
| Cold-chain monitoring and device feeds | `inventory`, `stock_recalls`, `integrations_sync` | Validated devices, excursion rules, quarantine and traceability |
| Supplier matching, payables and accounting export | `purchasing`, `invoices`, `payments`, `integrations_sync` | Actual accounting integration, chart-of-account/tax mappings and reconciliation |
| Cash close, deposits, partial payments, refunds and receivables | `payments`, `invoices`, `reports_quality` | Financial ledger invariants, provider evidence, allocations and permissions |
| Insurance, sponsorship, charity care and wellness entitlements | `insurance`, `wellness_plans`, `clients`, `invoices` | Partner interfaces, accepted terms, allocation and single-use benefit effects |
| Owner self-service bookings, documents and payment requests | `owner_portal`, `appointments`, `communications`, `payments` | Patient-specific booking and summary codes. A full account portal and payment provider remain external work. |
| SMS, email, WhatsApp, callbacks and preventive recall campaigns | `communications`, `integrations_sync` | Connected providers, current consent/authority, delivery status and clinical ownership |
| Video consultations and secure remote attachments | `telehealth`, `integrations_sync`, `records_privacy_documents` | Media provider, jurisdiction review, recording policy and regional processing |
| Microchip/identity registries and travel forms | `patients`, `travel_certificates`, `integrations_sync` | Actual registry APIs, current route requirements and authorized official issuance |
| Staff rosters, leave, supervision and equipment readiness | `resources_staffing`, `users_permissions` | Scope-of-practice permissions, collision checks, calibration and maintenance |
| Payroll, general ledger and enterprise HR | `integrations_sync`, `resources_staffing`, `reports_quality` | Separate ERP/HR integration; not claimed as a native payroll or accounting engine |
| Barcode scanners, label printers, analyzers and diagnostic devices | `integrations_sync`, `laboratory`, `inventory`, `dispensing` | Real device protocols, identity association, labels and failure handling |
| Templates, terminology, translation, retention and legal holds | `configuration_jurisdictions`, `records_privacy_documents` | Licensed terminology where needed, human language review and jurisdiction-specific approval |
| Audit, imports, export, support access, backups and disaster recovery | `platform_operations`, `records_privacy_documents`, `integrations_sync` | Actual execution evidence, access controls and restoration/reconciliation drills |
| AI note drafts, transcription, extraction and source-linked summaries | `integrations_sync`, `consultations`, `records_privacy_documents` | Connected model service, tenant/location controls, consent and professional review |

## 6. Release verification matrix

Maintain explicit evidence per module. Do not fill this table by counting navigation links.

| Gate | Required verification |
| --- | --- |
| Catalog integrity | 60 unique IDs; 607 fields; unique field keys per module; allowed field types; select options; nonempty states and primary actions |
| Flow mapping | Every F01–F50 has an owning module and every referenced module ID exists |
| Register behavior | Create, read, edit and version conflict paths; required/type/option validation; tenant/role denial; no dead save actions |
| Core clinical commands | Actual admission, care occurrence/outcome, condition, result review, accepted handover and discharge rules tested through dedicated APIs |
| No false side effects | Generic record creation/edit cannot sign, prescribe, administer, post stock, issue invoices, settle payments, grant access, trigger external messages or write audit records directly |
| Reliability | Duplicate requests, stale versions, retry after timeout, worker restart, reconnect and missing-plan admissions |
| Interface | Loading, empty, filtered-empty, validation, denied, network-failure and stale states; keyboard operation; mobile/tablet layout |
| Locale | Actual tested languages/directions, currency/unit formatting, time zones and reviewed documents; unverified translations labeled accurately |
| External systems | Each adapter explicitly reports disconnected, test, verified or degraded state based on observed evidence |
| Clinical / jurisdiction | Clinician and local reviewers approve enabled procedures, medicines, certificates and country rules for the launch scope |
| Recovery | Backup plus restore evidence, actual recoverable data loss/time and external-effect reconciliation |

## 7. Scope boundary and completion language

“All modules included” means all modules in this explicit catalog are discoverable and assigned a documented implementation status. It does not mean every possible species, specialty, jurisdiction, device, insurer or government service is already supported. New requirements extend this catalog through review rather than being silently omitted.

For the initial build, claim a working workflow register only where persistence, validation, tenancy and interface behavior have been demonstrated. Claim a dedicated workflow only after its domain tests pass. Keep provider-connected services and clinician/country-dependent functionality clearly marked until verified.

The default starter content is fictional. It supplies no diagnostic decision support, dose recommendations, species reference ranges, universal vaccination schedule, legal retention default, tax rate or withdrawal interval.

## 8. Catalog schema conventions

- IDs and field keys are stable snake_case. Runtime API envelopes may use camelCase as specified in the API contract; the contents of `data` use the catalog field keys.
- `states` are allowed descriptive register state values, not permission grants or transition commands.
- All `primaryAction` labels start with “Add” and end with “record” to avoid implying that form submission performs the named regulated action.
- Required references remain tenant-scoped and must be checked by dedicated domain services before use in operational commands.
- Dates use ISO calendar dates. Datetimes require the API's agreed ISO-8601/time-zone handling. Money and clinical measurements require currency/units and domain-specific decimal validation before authoritative use.
- `checkbox` values are booleans; `number` values are finite JSON numbers. Empty optional values must not be mistaken for a verified normal result.
- No secrets belong in generic records. Integration fields store secret-manager references, never actual API keys or passwords.


## Branch accounting update

Finance & reports includes Financial statements, General ledger and Supplier balances under Accounts. Reconciliation includes Bank reconciliation, Unmatched postings and Reconciliation history. These are six role-restricted operational views backed by journal entries and bank matches. Generic payment and invoice registers remain documentation. The [accounting walkthrough](ACCOUNTING.md) defines the internal ledger scope, export, close and external dependencies.

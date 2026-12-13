# Global Veterinary Application Blueprint

## 1. Recommended product direction

Build a veterinary practice platform around a shared patient record, a clear daily work queue, and a reliable path from first contact to follow-up. Give each role a focused workspace, and activate additional workflows according to practice type, species and jurisdiction.

The recommended first release is a complete companion-animal outpatient workflow in one carefully selected country. India is a practical candidate if the existing clinic relationships and support team are there. This is a launch assumption, not a restriction on the long-term design. If the first customers are mixed practices or large hospitals, the corresponding specialty or hospital workflows become launch requirements.

The product should help the vet finish a good consultation with less administrative work, the nurse carry out an unambiguous care plan, reception know who needs attention, the owner understand the next step and cost, and the practice maintain a sustainable business. Animal welfare is a product outcome too: handling preferences, quiet arrivals, appropriate isolation and dependable monitoring belong in the workflow.

The deliverables contain 50 original recommended workflow specifications, a representative matrix of 10 jurisdictions/markets, 29 acceptance scenarios, a data model, release gates, proposed usability measures and 36 primary-source references. This is a product requirements baseline, not implemented software or certification for every country. It does not prescribe drug doses, clinical protocols or treatment schedules.

Research method: official veterinary bodies, regulators, primary research and official product documentation were reviewed. Vendor capabilities are evidence of published features, not independent proof of usability, clinical outcomes, integration access or savings. Country examples demonstrate the need for local rules; each launch needs its own approved configuration and current source review. Research date: 13 December 2026.

## 2. What the research changes about the design

### 2.1 Share work across the team

AAHA's team-utilization example assigns work across reception, veterinary technicians and veterinarians. That supports a product centered on handoffs and legally appropriate delegation. The software should let the team prepare the visit and complete its own tasks while preserving the clinician's decisions and accountability. [S01]

### 2.2 Reduce the administrative load that users actually feel

FVE's small survey of 75 veterinarians found rising administrative work, with medication documentation and labeling a prominent burden. The sample is a useful problem signal, not a worldwide estimate. Measure local note completion, repeated entry, prescription preparation and callbacks before deciding which automation is valuable. [S11]

### 2.3 Help owners understand choices

A primary study with 1,614 responses found a preference for collaborative decisions, options with a clear recommendation, and explanation of current/future costs. Most respondents were Canadian, female and financially stable, so validate the experience in other populations. The proposed app should support understandable options, consent and spending limits rather than merely showing a signature box. [S12]

### 2.4 Use established product patterns, then test your version

| Product studied | Published pattern | Design implication |
| --- | --- | --- |
| ezyVet | Clinical templates, diagnostic connections, stock and multi-site functions. | Connect the clinical event, associated result, stock and financial work. [S13] |
| Provet | Triage and treatment tools, estimates, payments and claims. | Support the complete day and the exceptions around it. [S14] |
| Digitail | Shared visit Flowboard with role views and reversal actions. | Make current stage, next action and responsibility visible. [S15] |
| Vetspire | A specific queue for diagnostic reports not matched to a patient. | Integration exceptions need a review queue; automatic import alone is insufficient. [S16] |
| IDEXX Neo | Practice dashboard, patient search, callback and result tasks. | Small practices need fast retrieval and a short daily worklist. [S18] |
| Covetrus Pulse | Connected communications, scheduling, supply and prescription tools. | Keep connected tasks within a coherent practice experience. [S34] |
| SimplesVet, Brazil | Local communication, inpatient and fiscal-document features. | Country fit includes local documents, business processes and channels. [S17] |

Do not infer that a listed feature is native, available in every plan or supported in every country. Demonstrate the actual workflow with the intended clinic, equipment and integration contracts. A useful detail from SimplesVet's help documentation is that its WhatsApp Web shortcut does not itself store the conversation: opening a messaging app is different from integrating its record. [S36]

## 3. Product structure and role workspaces

Use four configuration layers: shared clinical/business core; practice/species modules; jurisdiction rules and integrations; and clinic preferences. Personal display preferences sit above these layers without altering safety or legal rules.

| User | Primary workspace | What a good experience achieves |
| --- | --- | --- |
| Veterinarian | My patients, current encounter, actionable results, approvals and unsigned notes. | Understand the patient quickly, document decisions, order care and finish the note. |
| Nurse/technician | Admissions, timed treatments, observations, recovery and handover. | Know what is due, permitted, completed or requires escalation. |
| Reception/client services | Calendar, arrivals, requests, estimates awaiting response and checkout. | Coordinate access and explain delays without interrupting the clinician repeatedly. |
| Pharmacy/stock staff | Authorized supply, labels, batch selection, low stock and quarantined items. | Supply the correct product and quantity with a traceable movement. |
| Owner/carer | Next appointment, approved care instructions, medicines, estimates and balances. | Know what to do and how to contact the practice. |
| Manager | Staffing, capacity, operational exceptions, finance and stock. | See problems that need action without micromanaging every consultation. |
| Farm/shelter team | Group/housing views, care tasks, location and restrictions. | Manage populations while preserving individual exceptions and authority. |
| Referring clinician | Referral status, relevant records, report and continuing-care responsibility. | Transfer information and responsibility clearly. |

A solo veterinarian can switch between these views. A nurse's permissions depend on local professional scope and competence, not simply on the job title stored in the app. Support staff should have individual accounts; price the product so adding a receptionist or nurse does not encourage shared credentials.

Keep the main navigation compact: Today, Calendar, Patients, Tasks/Results, Medicines/Stock, Finance and Management. Show optional surgery, inpatient, farm, shelter or boarding tools only when enabled and relevant. The client portal should work as a simple mobile web experience, with paper and assisted alternatives.

## 4. The connected care journey

The usual journey is request, preparation, arrival and triage, consultation, authorized care, clinical discharge, checkout and follow-up. Emergency care can enter at triage. Diagnostics, hospital admission and referral create parallel work that may remain active after the animal leaves.

```mermaid
flowchart TD
  A[Request and booking] --> B[Previsit preparation]
  B --> C{Arrival and clinical triage}
  C -->|Routine| D[Consultation]
  C -->|Urgent| E[Emergency care]
  D --> F[Plan, estimate and consent]
  E --> F
  F --> G[Diagnostics and treatment]
  G --> H{Ongoing care needed?}
  H -->|Yes| I[Hospital or referral]
  H -->|No| J[Clinical discharge]
  I --> J
  J --> K[Checkout and documents]
  G --> L[Results review and actions]
  K --> M[Follow-up and continuing care]
  L --> M
```

The visible visit board is a coordination aid, not the entire clinical truth. Keep separate states for the objects below.

| Object | Example states | Why separation matters |
| --- | --- | --- |
| Appointment | Requested, confirmed, arrived, cancelled, no-show. | A reservation does not prove attendance or treatment. |
| Encounter workflow | Open, active care, discharged, transferred, closed. | The visit can end while related clinical work continues. |
| Clinical note | Draft, signed, addendum. | A signed record has a different lifecycle from an unpaid bill. |
| Estimate/consent | Draft, shared, partially accepted, accepted, declined, superseded. | A changed plan can require new approval. |
| Order | Draft, authorized, in progress, completed, cancelled, discontinued. | Authorization does not prove performance. |
| Administration/dispense | Actual event, corrected by attributable amendment/reversal. | Events preserve what happened when orders change. |
| Result work | Received, matched, reviewed, communicated, next action assigned, review closed. | Import and review differ; future follow-up tasks remain open independently. |
| Invoice/payment | Draft, issued, partially paid, paid, credited/refunded. | A clinical episode can remain open after payment. |
| Task/referral | Assigned, accepted, in progress, completed or escalated. | A sent message does not transfer responsibility by itself. |

Every pending clinical action needs an owner, due time or review plan, and coverage when that person is unavailable. Use an exception worklist for overdue results, unassigned callbacks, incomplete consent, failed messages, stock discrepancies and unsettled payment events.

## 5. The consultation workspace

Give the clinician one coordinated working surface. On a desktop, show a compact patient summary beside the current note, with orders and care plan in a contextual panel. On smaller screens, use a clear single-column sequence and persistent patient identity. Avoid fitting the entire record into tiny panels.

The identity strip should show animal name/photo, species, sex/reproductive status, relevant identifier, weight with unit and date, significant reactions and handling/isolation needs. Make current patient and encounter unmistakable when staff switch records.

The summary should emphasize active problems, current medicines, important past procedures, latest relevant trends and pending results. Provide a chronological timeline and filters for medicine, diagnostics, procedures and communications. Show provenance and distinguish suspected, confirmed, historical, resolved and ruled-out information.

Support SOAP-style notes, narrative notes and specialty templates. Staff should capture a fact once and reuse it where appropriate. Save drafts automatically with visible state, restore interrupted work, and show concurrent edits. Common actions should be keyboard-accessible and reachable without navigating away from the encounter.

Useful shortcuts include favorite orders, approved bundles, reusable instructions and intentional entry of normal findings. A normal examination must not appear because a template was opened. Copied observations should retain provenance and require review before representing today's findings.

An order set should reveal its contents before authorization. A care bundle can propose medicines, nursing tasks and charges, but each item still has a proper clinical or financial state. Price changes and cancelled work must reconcile without changing the underlying clinical record.

## 6. Specialty and species modules

| Module | Additional workflows and data | Release boundary |
| --- | --- | --- |
| Companion-animal general practice | Household/animal relationships, preventive care, consults, medicines, basic diagnostics, discharge and follow-up. | Recommended initial segment. |
| Emergency/referral hospital | Triage, beds, timed care, monitoring, anesthesia, recovery, specialty teams and acknowledged handovers. | Hospital-ready only after actual shift and downtime validation. |
| Equine/mobile | Stable/location, owner/trainer/payer roles, passport, food-chain status, field records and vehicle stock. | Field connectivity and jurisdiction-specific medicine rules validated. |
| Farm/production | Premises, herd/flock/group membership, individual exceptions, group treatments and food restrictions. | Validate species, production system and applicable withdrawal logic. |
| Shelter/rescue | Intake/custody, quarantine, foster/housing, population tasks, adoption and reclaim outcomes. | Validate operational/legal custody and record-sharing rules. |
| Exotic/wildlife/zoo/aquatic | Species-specific husbandry/environment, individual or population data, specialist records and permits. | Separate specialist discovery before claiming support. |
| Reproduction/rehabilitation/behavior/nutrition | Longitudinal goals, related animals, sessions, observations and outcome review. | Clinically maintained templates and permission rules. |
| Boarding/grooming/retail | Resource booking, belongings, daily care, pickup authority and service billing. | Optional; clinical escalation stays connected. |

Examples demonstrate why these distinctions matter: UK horse-medicine guidance makes passport/food-chain status relevant to treatment; US extra-label food-animal guidance requires appropriate withdrawal-related controls; shelter guidelines address population and foster contexts. These examples do not define the full law for every country. [S08, S09, S10]

## 7. Country and state policy packs

Each pack should control professional authority, the clinical relationship, permitted prescribing/dispensing, required documents, record retention, privacy, local finance and available integrations. Separate laws, regulator guidance, professional guidelines and clinic preferences in the source register.

| Jurisdiction | Verified example | Recommended product response | Launch verification | Sources |
| --- | --- | --- | --- | --- |
| United States | Federal VCPR for extra-label use/VFDs cannot be established solely remotely; state rules also govern practice and prescribing. | Track location, clinician licenses, examination/premises evidence and intended drug use; evaluate permission for each action. | Review each launch state, controlled medicines, pharmacy and facility requirements. | S05 |
| Canada: Ontario example | Telemedicine has facility/relationship requirements; prescribing has additional conditions, including limited virtual-exam provisions for immediate short-term noncontrolled supply. | Separate relationship validity from prescription authorization and retain evidence of the relevant exception. | Validate other provinces separately; the Ontario example is not a Canada-wide rule. | S30 |
| United Kingdom | Under-care assessment and prescribing requirements vary by medicine and circumstances; records need traceable amendments and careful personal-data sharing. | Store assessment evidence, in-person coverage, relevant justifications, consent scope and immutable signed history. | Review GB/NI differences, medicine rules, retention by record class and local privacy duties. | S03, S04, S33 |
| European Union | Regulation 2019/6 gives antimicrobial prescriptions five-day validity; national dispensing and record rules also apply. This is not a five-day treatment limit. | Store issue/expiry separately from treatment duration; support food-chain/withdrawal data and national documents. | Validate each member state, authorized products, e-prescribing and fiscal/privacy integrations. | S23 |
| India | NITI livestock telemedicine guidance is explicitly advisory. DPDP Rules 2025 have phased commencement. | Capture registered vet, keeper, animal, consent and escalation; make privacy/document rules effective-dated. | VCI/state practice and medicine requirements; local tax classification, payment/document flows and applicable privacy commencement. | S24, S32 |
| Australia: Queensland example | Queensland guidance addresses registration, approved premises, consent, adequate information and continuity for telemedicine. | Evaluate animal location, professional authority, clinical suitability and local follow-up each time. | Review each state/territory and relevant medicines schedules; do not reuse Queensland settings nationally. | S25 |
| Brazil | Resolution 1465 distinguishes teleconsultation, teletriage and other remote services; prior relationship and urgency restrictions affect permitted actions. | Classify service type before enabling diagnosis or prescribing; provide Portuguese records and local fiscal adapters. | Current CFMV/CRMV, privacy, signature and fiscal obligations; emergency/disaster exceptions need precise local review. | S26, S17 |
| Singapore | Telehealth guidance includes in-person relationship review with a maximum 12-month interval; import conditions differ by origin and link chip IDs to records. | Keep relationship evidence/review date and a route-specific travel case with document deadlines. | Validate AVS licensing, permitted exceptions, current travel origin categories and actual certificate authority. | S27, S31 |
| United Arab Emirates | Resolution 27/2026 requires electronic case and controlled-drug registers and specifies at least three-year retention for listed records. | Link numbered prescription, actual supply/administration, lot, patient and prescriber; configure record-class retention. | Review applicable establishment category, emirate requirements, current medicine rules and Arabic/fiscal documents. | S29 |
| South Africa | Rule 6 requires relevant individual-animal records for five years from last visit, daily electronic backups, off-site backup storage and dated supplements. | Use retention per record class, recoverable backup evidence, individual/group records and auditable addenda. | Validate facility/role category and associated medicine, privacy and record obligations. | S28 |

The table deliberately uses specific jurisdictions. Brazil represents a Brazilian example, not every Latin American country; Ontario and Queensland do not establish all Canadian or Australian rules. Unlisted markets need research and local approval before activation. Subnational, species, practice and transaction differences may matter within a country.

A rule should store jurisdiction and scope; authority type and source URL; effective-from/to dates; reviewer and review date; required evidence; permitted outcomes; supported exception/justification; automated test examples; and a version. Preserve the version applied to each historical decision. Updating a rule should not rewrite why an earlier prescription or document was issued.

Useful outcomes are allowed, additional information required, clinician review required, in-person care required, or prohibited. Explain the relevant next step in ordinary language. Keep mandatory rules outside ordinary clinic preferences. A legally permitted emergency exception needs a qualified decision-maker, reason and audit trail; it is not a universal bypass button.

Localization also includes language, right-to-left layout, Unicode names, flexible addresses, international phone numbers, currency decimals, local date/time display, and local printers. The clinician interface language and owner-document language may differ. Preserve clinical units and original values alongside normalized quantities. Use decimal arithmetic for money and defined rounding for each currency/document regime.

Local payment methods, taxes and fiscal documents need actual adapters and accounting review. Services and products can have different treatment. A PDF invoice is not automatically a valid government-integrated fiscal document. Do not hard-code a blanket India GST rate, worldwide VAT rule or a universal record-retention period.

## 8. Recommended information model

| Entity | Meaning | Design rule |
| --- | --- | --- |
| Tenant | Contract/security boundary | Owns organizations, access, files and configuration. Never infer tenancy from a request body alone. |
| Legal entity / Branch | Financial/legal unit / operating location | One tenant can contain several entities; each branch has timezone, resources, stock and relevant settings. |
| Staff / Professional credential | Person and authority | Role permissions also depend on jurisdiction, credential, competence and supervision. |
| Party | Person or organization | Owners, carers, farms, shelters, payers, insurers, suppliers and referring practices. |
| Animal / Animal group / Premises | Clinical subject | Support individual identity and groups with time-bound membership at treatment events. |
| Animal-party relationship | Authority and dates | Keep consent, collection, portal access and payment responsibility independently scoped. |
| Appointment / Resource reservation | Planned attendance | Do not equate a booked service with care performed; reserve staff and physical resources. |
| Encounter / Care episode | Visit / longitudinal care | One episode can span visits, locations, specialty teams and pending results. |
| Problem / Observation | Clinical fact | Keep certainty, status, author, provenance, time and explicit units. |
| Clinical note / Addendum | Narrative record | Draft versions; signed note immutable; later correction/addendum linked to original. |
| Plan / Estimate / Consent | Proposal / price / authorization | Link versions while retaining independent clinical and financial meanings. |
| Clinical order | Authorized instruction | Diagnostic, procedure, medicine, monitoring or nursing order; amend prospectively. |
| Specimen / Result / Imaging study | Diagnostic work | Preserve accession, original files, report versions, reference ranges and assigned reviewer. |
| Prescription / Dispense / Administration | Instruction / supply / actual dose | Independent quantities and times; link each event to responsible staff and product lot. |
| Product / Formulation / Batch | Catalog and traceability | Local authorization, concentration, units, expiry and stock location. |
| Stock movement | Inventory ledger | Receipt, transfer, usage, supply, waste, quarantine and adjustment with references. |
| Invoice / Credit / Payment allocation | Financial ledgers | Issued documents and amendments immutable; provider transaction IDs unique. |
| Insurance claim / Plan entitlement | External payer / contractual benefit | Adjudication and payment distinct; benefits redeemed once. |
| Task / Handover | Responsibility | Required owner/team, due time, priority, backup and status. |
| Communication / Delivery | Contact and channel status | Separate outbound attempt, provider delivery, response and clinical completion. |
| Document / Certificate | Versioned artifact | Template version, content hash, issuer, signature and official endorsement where required. |
| Policy pack / Rule version | Jurisdiction logic | Source authority, effective date, scope, reviewer, evidence and allowed exceptions. |
| Audit event / Access grant | Governance | Who accessed/changed/shared what, why, when and within which tenant. |
| Integration event / Outbox / Sync event | Reliable exchange | Idempotency, retries, original payload references, conflict state and reconciliation. |

Use relational tables for core identities, relationships, orders, actual events, stock and financial ledgers. Versioned JSONB can support flexible specialty forms and country configuration, while searchable/reportable clinical facts should retain explicit types, units and relationships. Avoid an entire clinical database represented by a single note JSON document.

Store event time and entry time separately. Preserve timezone context for appointments and instructions, particularly cross-border or daylight-saving changes. Retain original diagnostic reports, source reference ranges and report versions. Structured vocabulary can improve retrieval, but must allow clinically meaningful free text. Evaluate VeNom and VetSCT mappings and applicable licenses instead of inventing incompatible codes for every clinic. [S21, S22]

## 9. Architecture aligned to the development stack

For a team already working with Angular, C#/.NET and PostgreSQL, start with a modular .NET application, an Angular clinical interface and a responsive owner portal. Separate modules for identity/access, scheduling, clinical care, diagnostics, medicines/stock, finance, communications and country policies through clear interfaces. Keep deployment and transaction management manageable while boundaries remain explicit.

Use PostgreSQL for transactional data; object storage for documents and images; background workers for messages, imports and external integration; and a durable event/outbox mechanism so accepted work can be retried safely. SignalR can update shared boards and task counts, but the database/API remains authoritative. Use server pagination and targeted projections for long histories. Load the current encounter promptly and retrieve large imaging/documents on demand.

Shared-database tenancy can be an initial choice if isolation is systematically enforced. Validate tenant and branch scope on the server, use composite tenant-aware keys/constraints where appropriate, and isolate file paths, caches, search, realtime channels, workers, exports and AI retrieval as well. PostgreSQL RLS is useful additional protection; privileged and table-owner behavior must be considered. Run the app with appropriate restricted roles and test cross-tenant access. [S20]

Offer regional deployments or stronger database isolation when justified by legal, contractual, scale or enterprise requirements. Do not claim that changing the hosting country alone establishes privacy compliance. Backups, remote support, subprocessors and cross-border access also need review.

Begin with the integrations required by pilot clinics: one diagnostic provider, essential printers/scanners, one local payment method/provider and appropriate messaging. Then add imaging/PACS, insurers, wholesalers, accounting and registries according to real demand and available authorized interfaces. Store raw external identifiers, mapping versions and delivery state. Failed or unmatched messages belong in a staffed exception queue.

If extending Odoo instead of building a new platform, assign one source of truth for each domain before implementation. For example, Odoo may own accounting and procurement while a veterinary clinical service owns encounters and treatment. Both systems must not independently post the same invoice or stock movement. Price the synchronization, identity mapping, upgrade testing and failure recovery work before choosing that route.

Rust is an option for a measured performance-critical component, not a prerequisite for a usable veterinary app. Initial speed and reliability are more likely to depend on correct data access, small responses, indexed queries, background work and dependable integration than on replacing the primary language.

## 10. Transaction and workflow invariants

1. Patient identity remains valid when ownership, group membership or branch changes. Duplicate merges are reviewed and traceable.
2. Proposed, consented, ordered, performed, dispensed, administered and invoiced are distinct facts. A billing credit cannot rewrite whether a treatment happened.
3. A medication calculation exposes its weight/time, units, concentration and dose basis. Actual administration history informs applicable withdrawal calculations.
4. Clinical responsibility survives checkout. Results, referrals and callbacks remain owned until resolved or accepted by the next team.
5. Signed notes and actual care events retain their history. Prospective order changes never rewrite past administrations.
6. Retries are safe: a repeated payment or integration event does not create duplicate charges, administrations or stock movements.
7. Country rules, forms, protocols and formularies are versioned. Historical decisions retain the versions used.
8. Communications recheck current ownership, death status, consent and plan at send time, including messages already queued.
9. Offline work has declared limits and visible stale/sync state. Conflicting clinical events require reconciliation, not last-write-wins.
10. Every safety-critical failure is observable and actionable, with a named responder and a usable continuity procedure.

Implementation examples: write the confirmed clinical event, its appropriate stock movement, proposed charge and outbox event in one transaction where they share a database boundary. Use unique event keys to make retries idempotent. When external systems are involved, track pending/confirmed/failed state and reconcile rather than pretending distributed steps are atomic. Do not hold a database transaction open while waiting for a client to approve an estimate.

Use optimistic concurrency for collaborative documentation and explicit protection for resource reservations and stock allocation. A stale screen must not silently overwrite a changed order. Integration access credentials need scopes and rotation; logs should avoid unnecessary clinical or client content.

## 11. AI, automation and clinical control

The core practice workflow should remain fully usable without AI. High-value optional assistance includes a source-linked history summary, a draft note from consented dictation, structured extraction from imported records, and draft owner instructions based on the approved plan.

Show which content came from the owner, a prior document or AI. Make source review available, distinguish inference from recorded fact and require an authorized clinician to approve clinical output. Never invent normal findings, diagnoses, doses, consent or proof that care was performed. A generated draft should not autonomously prescribe, alter a medicine order, submit a claim, issue an official certificate or contact a client.

Keep ordinary reminders and task routing deterministic and auditable. Define consent and retention for audio, minimize unnecessary storage, control subprocessors and prevent cross-tenant retrieval. Clinic data should not enter model training without the specific agreed basis. Test wrong-patient context, stale history, hallucinated findings and outages before any assisted feature reaches clinical use.

## 12. Ease of use and measurable happiness

Treat staff and owner satisfaction as outcomes to validate. Fast throughput alone can hide longer after-hours work, missed monitoring or pressure on clients. Combine task timing, error rates, note quality, staff feedback and owner understanding.

| Measure | Proposed pilot target | How to evaluate |
| --- | --- | --- |
| Known-patient retrieval | At least 95% unaided success; median under 10 seconds | Measure from search intent to correct chart on realistic data; track wrong-record attempts. |
| Returning-patient check-in | Median under 30 seconds after identity is confirmed | Exclude actual clinical triage time; compare baseline and role workload. |
| Routine appointment booking | Median under 60 seconds when a suitable slot exists | Include resource selection and confirmation; do not game by omitting essential steps. |
| Interface response | 95th percentile under 2 seconds for routine chart/board actions on agreed hardware/network/load | Measure end-to-end user experience and document the test conditions. |
| After-hours documentation | Initial goal: at least 25% less time than clinic baseline | Design hypothesis, not proven savings; preserve independently reviewed note quality. |
| Actionable-result ownership | 100% have a named reviewer or covering team | Review timeliness uses clinically defined priority targets, not one universal deadline. |
| Saved-work resilience | No lost acknowledged saves in failure and recovery scenarios | Distinguish a locally saved draft from server confirmation; test actual failure cases. |
| Transaction integrity | No duplicated payment, charge or stock movement in retry/concurrency tests | Unique event identity and reconciliation are verified with integration failures. |
| Usability by role | At least 90% complete core role tasks after brief training without assistance | Report role and task breakdown; repeat with new staff and accessible input methods. |
| Owner understanding | Improve baseline understanding of medicine plan, warning signs and next step | Use brief teach-back/feedback in appropriate situations, with language/access needs included. |
| Staff experience | Improve each role workload rating without increased overtime or missed care | Use private qualitative feedback alongside aggregated metrics; avoid punitive leaderboards. |
| Accessibility | WCAG 2.2 AA design target plus task-based testing | Include keyboard, screen reader, zoom, touch, contrast, RTL and low-bandwidth use. |

These are proposed starting targets, not researched industry benchmarks or achieved results. Set baselines with real staff, realistic records, clinic hardware and typical connectivity. Measure each role separately and investigate slow or failed tasks qualitatively.

Use progressive disclosure, consistent action placement, a predictable back path, clear empty/error states, visible autosave and safe reversal of reversible actions. Preserve history for signed/financial records. Reserve interruptive alerts for decisions requiring attention, and measure alert overrides and burden.

Adopt WCAG 2.2 AA as the design target and validate with assistive technology and real tasks. Include keyboard access, focus visibility, readable contrast, usable touch targets, error explanations and authentication that works with assistive tools. [S19]

Service quality belongs in the product: responsive support, predictable updates, a training/sandbox environment, clear incident communications and complete data export. Transparent pricing should identify costs for messages, payment processing, AI, migrations and integrations. Do not put safe records or basic staff access behind incentives that encourage unsafe workarounds.

## 13. Delivery plan and launch gates

| Phase | Deliverable | Scope | Exit gate |
| --- | --- | --- | --- |
| P0 | Discovery and design validation | Choose first segment and country; observe full shifts; collect de-identified examples; prototype main visit and key exceptions. | Clinical sponsor and every role agree on flows; baseline task/workload measures exist. |
| P1 | Complete outpatient pilot | Identity, booking, board, consultation, orders/results with backup coverage, basic referral handover, estimates/consent, medicines, vaccines, billing, stock, communications, audit, export and continuity. | Realistic visits complete end to end; safety, tenant boundaries, reconciliation, restore and country documents pass. |
| P2 | Hospital workflows | Surgery/anesthesia/dental, inpatient nursing, hospital-wide 24-hour coverage, departmental handovers, deeper diagnostics integrations and referral portals. | Hospital staff validate full shifts, recovery, missed-dose scenarios and outage procedures. |
| P3 | Additional launch countries | Effective-dated professional/medicine/privacy/document/fiscal rules, local integrations, translations and support. | Local clinical/legal/accounting review and relevant acceptance scenarios completed for each supported jurisdiction. |
| P4 | Specialty practice packs | Equine/mobile, farm/herd, shelter, exotic/specialist, reproduction and optional service modules. | Each pack is tested with its actual users and declares supported species, practice types and limitations. |
| P5 | Advanced assistance and optimization | Optional voice/AI drafts, source-linked summaries, advanced analytics and capacity assistance. | Demonstrated workload benefit with clinical review, privacy controls and reliable fallback. |

Sequence by usable journeys, not by isolated feature counts. The initial pilot should complete a routine visit, a sick visit with diagnostics, a medication request and a follow-up, including billing and inventory consequences. Security, audit, export, safe corrections, backup recovery and essential country documents belong in the first live release.

A credible plan needs named capability across veterinary product leadership, UX research/design, frontend, backend, integration, QA/automation, operations/security and local clinical/accounting review. People can cover several responsibilities, but the responsibilities cannot be omitted. A global launch date or budget cannot be responsibly fixed before the first country, practice type, integration access, migration scope and team are selected.

Pilot initially with a small number of committed clinics in the chosen segment. Include a solo/small team, a busy multi-vet clinic and different connectivity/access needs where relevant. Observe real work with appropriate permission and de-identified research material. Add an actual hospital before claiming inpatient capability and an actual field practice before claiming offline mobile readiness.

Run a test migration, compare record and financial totals, rehearse common and exception cases, agree a cutover/rollback plan and provide live support during transition. Prefer controlled parallel validation to making staff type every encounter twice indefinitely.

## 14. Acceptance scenarios and completion criteria

The workbook contains 29 concrete scenarios with the associated workflow IDs. They cover ordinary tasks and risks that cannot be assessed with a happy-path demonstration alone.

| Scenario | Workflow IDs | Situation and action | Expected result |
| --- | --- | --- | --- |
| T01 | F03,F09 | A trainer brings a horse but may not authorize surgery. Staff opens the consent step. | The system shows actual authority and routes approval to an authorized person. |
| T02 | F04,F10 | Two animals share a name and owner surname. A sample is labeled or matched. | A second identifier and order/specimen link distinguish them. |
| T03 | F19 | An unidentified emergency animal arrives. Staff starts urgent care. | A provisional reliable identity and clinician assignment work without a completed payer form. |
| T04 | F09,F37 | The client accepts only part of an estimate. Orders and invoice drafts are generated. | Only appropriately authorized work proceeds; performed items remain separately confirmed. |
| T05 | F11,F21 | A result arrives after discharge while the ordering vet is absent. The result enters the platform. | A named covering reviewer receives it; payment/visit closure does not hide it. |
| T06 | F11 | A lab sends a corrected report. The correction is imported. | Prior report remains and clinical review reopens with correction visibility. |
| T07 | F13 | A medicine has a different concentration from the previous supply. The user selects the new product. | Dose/volume basis is recalculated and reviewed; an old volume is not blindly reused. |
| T08 | F20 | An inpatient order changes after two doses were given. The new schedule is saved. | Past administrations remain unchanged and future tasks reflect the new order. |
| T09 | F20,F46 | Two devices attempt the same scheduled administration. Events are submitted or synchronized. | Duplicates/conflicts are detected and the clinical team resolves uncertain actual administration. |
| T10 | F38 | Payment succeeds but the browser times out. The client/staff retries. | The provider transaction is reconciled and the invoice is not charged twice. |
| T11 | F35 | A completed clinical event is delivered twice by an integration. The worker processes both messages. | Only one associated stock movement and charge proposal exist. |
| T12 | F45 | An animal has a new owner. Both new and former owners attempt portal access, including an existing session. | New-owner views exclude former-owner private/financial data; former-owner access and active sessions are re-evaluated against effective authority and applicable rights. |
| T13 | F26,F41 | A vaccination message is already queued when an animal dies. The send job runs. | It checks current suppression and does not send that reminder. |
| T14 | F28 | A treated animal moves to another herd. The group membership changes. | Treatment-era membership and applicable food-chain restrictions remain linked to the animal/group history. |
| T15 | F25 | Travel date or destination changes. The travel case is edited. | Deadlines and official requirement checks reopen; an old completed certificate status is not silently reused. |
| T16 | F24 | The remote caller is in a different jurisdiction. The consultation location is captured. | Licensing, relationship and prescribing are re-evaluated before restricted actions. |
| T17 | F46 | A clinician writes a draft during a connection failure. The connection returns. | The draft is recoverable, sync state is visible and conflicting signed records require reconciliation. |
| T18 | F42,F49 | A user switches tenant or branch. The app loads cached records and realtime updates. | No data from an unauthorized tenant, file, search result or channel is exposed. |
| T19 | F02 | Historical records include old medicines and invoices. Migration runs. | It preserves history without sending new recalls, deducting stock or recreating charges. |
| T20 | F17,F18 | Extra dental work is found under anesthesia. The team records the new findings. | Consent limits and required additional authorization are visible before the changed plan proceeds. |
| T21 | F36 | A batch is recalled after several branches used it. The recall is entered. | Affected stock is quarantined and linked patient actions are enumerated. |
| T22 | F08,F45 | A signed note contains a factual error. The author corrects it. | A dated attributable addendum preserves the original. |
| T23 | F05,F48 | Two people reserve the same room and team concurrently. Bookings submit. | Conflict is resolved atomically and only supported reservations are confirmed. |
| T24 | F22,F41 | An owner has no smartphone and needs another language. The visit is discharged. | Staff can provide reviewed translated or assisted paper instructions and record the communication. |
| T25 | F49 | The primary service and database are unavailable. The recovery drill runs. | The tested continuity and restore procedure meets the contracted limits and reconciles remaining work. |
| T26 | F13,F37 | A charge is credited for a service that was actually delivered. Finance issues the credit. | The clinical event and actual inventory consumption remain true; only appropriate financial entries reverse. |
| T27 | F39 | An insurer rejects a claim. The claim status changes. | The original care record is unchanged and financial responsibility is explicitly reconciled. |
| T28 | F08,F50 | AI proposes a normal finding absent from the source note. The clinician reviews the draft. | Unsupported content is distinguishable and can be rejected; no automatic signing or clinical execution occurs. |
| T29 | F13,F35 | A controlled medicine has a partial administration, wastage and a later physical-count discrepancy. Staff posts the events and reconciles the register. | Actual administration and wastage reconcile to stock; required authorization/witness fields apply; the discrepancy is escalated without silently changing the running balance. |

Release only when clinical safety findings are resolved or the affected feature is explicitly excluded, tenant/access tests pass, financial/stock reconciliations hold, data can be exported, and recovery has been demonstrated. Adjust performance and availability commitments to the actual architecture and supported workload. A feature hidden behind a toggle still needs a safe activation process.

## 15. Workflow specification catalogue

All sequences below are original recommended software workflows, informed by the cited sources. Source IDs identify relevant design inputs; they do not make every step a legal obligation or a verbatim clinical protocol. Clinical choices and professional permissions must be validated locally.

Each specification states its trigger, responsible lead, sequence, essential information, exceptions and a concrete completion condition. The workbook makes these fields filterable and adds implementation status, assignee and notes columns for the development team.

### F01. Practice setup and permission design

**Area:** Foundation | **Enablement:** Core

**Lead:** Practice manager and clinical lead

**Trigger:** A practice joins the platform.

1. Choose legal organization and country/state
2. Create branches, hours and emergency arrangements
3. Register staff and professional roles
4. Configure rooms, services, stock locations and price/tax mappings
5. Approve country and species templates
6. Run a complete rehearsal before activation

**Essential information:** Tenant, legal entity, branch, clinician licenses, roles, locale, timezone, policy version.

**Exception paths:** A solo vet can hold several roles; an enterprise can have several legal entities. Clinic preferences cannot disable mandatory country controls.

**Complete when:** Named clinical and operational owners approve setup; every staff role can complete its permitted tasks.

**Relevant evidence:** [S01, S03, S20].

### F02. Data migration and clinic onboarding

**Area:** Foundation | **Enablement:** Core

**Lead:** Migration lead and clinic champion

**Trigger:** A clinic changes systems or imports paper records.

1. Inventory source data and authority
2. Map clients, animals, codes, balances and attachments
3. Import a trial copy
4. Review duplicates, sample histories and financial control totals
5. Train each role with realistic cases
6. Freeze or delta-import changes
7. Reconcile and activate with a rollback plan

**Essential information:** Legacy identifiers, source timestamps/authors, mapping version, import batch, reconciliation report.

**Exception paths:** Never merge by animal name alone. Preserve unresolved mappings and original documents. Historical orders must not trigger new charges, recalls or stock deductions.

**Complete when:** Clinic signs off clinical samples, active medicines, appointments, inventory and balances; export and recovery procedures are demonstrated.

### F03. Clients, carers, consent authority and payers

**Area:** Identity | **Enablement:** Core

**Lead:** Reception with authorized clinical review

**Trigger:** A person or organization takes responsibility for an animal.

1. Search for existing party
2. Create or update person/organization
3. Link animal and relationship
4. Verify decision, record-access and spending authority
5. Capture preferred language and channel
6. Invite portal access with an appropriate scope

**Essential information:** Owner, keeper, fosterer, trainer, emergency contact, payer, authority scope, effective dates and verification evidence.

**Exception paths:** Joint owners, disputes, minors, absent owner and charity-funded care require explicit authority handling. A payer or chip registration is not automatically proof of consent authority.

**Complete when:** Staff can identify who can approve care, receive information and pay; portal permissions match those roles.

**Relevant evidence:** [S03, S04].

### F04. Animal identity and longitudinal record

**Area:** Identity | **Enablement:** Core

**Lead:** Reception and clinical team

**Trigger:** A new animal or imported animal history is registered.

1. Search by available identifiers
2. Create internal animal ID
3. Capture species, sex/reproductive status, age certainty and appearance
4. Add chip/tag/passport where available
5. Review imported records
6. Establish active problems, medicines, reactions and handling needs

**Essential information:** Patient ID, photo, species/breed, exact or estimated birth date, identifiers with issuer, provenance and verification status.

**Exception paths:** Unknown name, no microchip, multiple similar animals and temporary emergency IDs must work. Identity correction and reviewed duplicate merge preserve old references and history.

**Complete when:** A staff member can distinguish the animal reliably and see which facts are reported, imported or verified.

**Relevant evidence:** [S04, S35].

### F05. Booking, resources, cancellations and waitlists

**Area:** Access | **Enablement:** Core

**Lead:** Reception or owner self-service

**Trigger:** A visit is requested by phone, online, message or referral.

1. Collect animal and visit reason
2. Route urgent concerns to staff
3. Match service, skills, duration and resources
4. Offer a suitable slot or staffed waitlist
5. Confirm arrangements and any deposit policy
6. Send preparation
7. Support reschedule, cancellation or no-show follow-up

**Essential information:** Appointment, service, required resources, timezone, clinician, reason, referral link, communication preference.

**Exception paths:** Simultaneous bookings need collision prevention. Allow multiple animals with distinct encounters, accessibility needs, late arrivals and reserved urgent slots.

**Complete when:** The slot is reserved once, the client knows where/when to arrive, and clinical urgency has an explicit route.

**Relevant evidence:** [S15, S18].

### F06. Previsit intake and preparation

**Area:** Access | **Enablement:** Core

**Lead:** Nurse/technician and reception

**Trigger:** A confirmed appointment needs preparation.

1. Send a short reason-specific form
2. Collect current concerns, medicines and external records
3. Label owner-reported information
4. Review clinical risks and preparation needs
5. Assign missing-information tasks
6. Present a concise previsit summary

**Essential information:** Client priorities, symptom history, home media, reported medication, source documents, preparation acknowledgment.

**Exception paths:** Offer phone or staff-assisted entry. Do not demand a smartphone. Changed symptoms or infectious concerns route to clinical reassessment.

**Complete when:** The next clinician sees verified context and remaining questions without retyping the questionnaire.

**Relevant evidence:** [S01, S03].

### F07. Arrival, clinical triage and nursing intake

**Area:** Access | **Enablement:** Core

**Lead:** Reception then appropriately qualified clinical staff

**Trigger:** An animal arrives or deteriorates while waiting.

1. Confirm animal identity
2. Mark arrival
3. Clinically assess urgency and infection precautions
4. Allocate team and room
5. Gather relevant history, weight and observations
6. Hand over with reason, findings and open tasks

**Essential information:** Arrival time, clinician-assigned priority, weight/unit/date, handling needs, infection precautions, room and responsible team.

**Exception paths:** Time-critical care can use minimal registration. Clinical triage can override booking order. Identity or payer details may be completed after necessary urgent care.

**Complete when:** The animal is in the correct care stream and a named team owns the next action.

**Relevant evidence:** [S01].

### F08. Consultation, problem list and care planning

**Area:** Clinical | **Enablement:** Core

**Lead:** Veterinarian

**Trigger:** A clinician starts the assessment.

1. Review current concerns and relevant history
2. Examine and record findings
3. Update problem status and diagnostic certainty
4. Discuss clinically appropriate options
5. Select plan and monitoring
6. Sign or retain a clearly labeled draft
7. Assign orders and follow-up

**Essential information:** Subjective history, observations, assessment, problem links, suspected/confirmed/resolved status, author and time.

**Exception paths:** Support interruptions and concurrent team contributions. Historical conditions require review; they must not silently become new diagnoses or current normal findings.

**Complete when:** Assessment, decisions and responsibilities are intelligible to the next clinician, with no unexplained duplicate problems.

**Relevant evidence:** [S01, S21, S22].

### F09. Estimates, informed choices and consent

**Area:** Clinical | **Enablement:** Core

**Lead:** Veterinarian with trained team support

**Trigger:** A plan needs client authorization or changes materially.

1. Prepare reasonable care options and expected costs
2. Explain benefits, risks and uncertainty
3. Verify authorized decision-maker
4. Record agreed, declined and deferred items
5. Capture estimate version, consent scope and spending limit
6. Re-approve material changes
7. Release authorized work

**Essential information:** Clinical consent and financial approval separately, language, signer, timestamp, estimate version, limits and contact fallback.

**Exception paths:** Partial approval, owner unreachable, changed intraoperative findings and emergency legal exceptions require explicit outcomes. A signature alone does not document the discussion.

**Complete when:** The team knows what is authorized and the owner understands the selected plan and financial limits.

**Relevant evidence:** [S03, S12].

### F10. Laboratory orders and sample tracking

**Area:** Diagnostics | **Enablement:** Core

**Lead:** Ordering vet and sample team

**Trigger:** A diagnostic test is authorized.

1. Place order with clinical question
2. Confirm patient and sample requirements
3. Label and collect sample
4. Record collector and collection time
5. Dispatch or process
6. Track expected results
7. Handle rejection or recollection

**Essential information:** Order ID, patient/specimen identifiers, specimen type, collection/dispatch timestamps, destination and accession.

**Exception paths:** Insufficient or mislabeled sample, cancelled test, failed analyzer and duplicate external order must be visible. Recollection is linked to the original request.

**Complete when:** Every sample has an accountable route and every outstanding order has an expected-result task.

**Relevant evidence:** [S13, S14].

### F11. Results review, communication and follow-through

**Area:** Diagnostics | **Enablement:** Core

**Lead:** Named reviewing vet and coverage team

**Trigger:** A lab or imaging result arrives, is corrected, or is overdue.

1. Match result to patient and order
2. Quarantine unmatched reports
3. Apply urgency and coverage routing
4. Clinician reviews interpretation
5. Record owner contact and explanation
6. Create and assign required next actions
7. Close review after communication and accepted handoff; follow-up tasks remain open independently

**Essential information:** Original report, result version, source reference ranges/units, reviewer, acknowledgment, communication attempts and action status.

**Exception paths:** Corrected reports reopen review; discharged patients remain visible. An absent vet has backup coverage. A delivered message is not proof the client understood a critical instruction.

**Complete when:** No actionable result is ownerless; review closes after appropriate communication and accepted task handoff, without closing future monitoring.

**Relevant evidence:** [S16, S04].

### F12. Imaging and external interpretation

**Area:** Diagnostics | **Enablement:** Core with integration expansion

**Lead:** Veterinarian and imaging team

**Trigger:** Imaging is ordered.

1. Record question, body region and identity
2. Arrange preparation and any sedation pathway
3. Acquire images with correct patient association
4. Store original study and request report
5. Review interpretation
6. Explain findings and link the care decision

**Essential information:** Imaging order, study/accession identifiers, anatomical site/laterality, files, report versions and interpreter.

**Exception paths:** Images and reports can arrive separately. Wrong-patient association needs controlled correction. Use validated vendor adapters for modality worklists and image viewing.

**Complete when:** Images, interpretation and clinical action are linked to the encounter and longitudinal history.

**Relevant evidence:** [S13, S14].

### F13. Prescription, dispensing and administration

**Area:** Medicines | **Enablement:** Core

**Lead:** Prescribing vet and authorized dispensing team

**Trigger:** Medication is considered or an approved prescription is fulfilled.

1. Check jurisdiction, professional authority and clinical eligibility
2. Select local product/formulation
3. Review species, dated weight, reactions, dose basis and units
4. Authorize prescription
5. Dispense quantity and batch or schedule administration
6. Produce reviewed directions/label
7. Record counseling and follow-up

**Essential information:** Product/concentration, dose calculation basis, route, frequency, duration, prescriber, batch/expiry, supplied quantity and actual administration.

**Exception paths:** Substitution, split pack, partial supply and wastage are distinct. Changing concentration needs recalculation/review. Controlled medicines require the applicable register, authorizations and witness records; use maintained clinical references.

**Complete when:** Authorized, dispensed and administered quantities are distinguishable; stock and billing reflect actual events.

**Relevant evidence:** [S05, S08, S23, S29].

### F14. Repeat prescriptions and medication pickup

**Area:** Medicines | **Enablement:** Core

**Lead:** Prescribing vet and pharmacy/reception

**Trigger:** An owner requests another supply.

1. Identify medicine and request
2. Check last review and monitoring requirements
3. Route for professional decision
4. Approve, adjust, decline or book recheck
5. Prepare authorized supply
6. Notify and verify collection
7. Close request or manage noncollection

**Essential information:** Request reason, review evidence, approval, repeats allowed, prescription validity, collection and supply status.

**Exception paths:** An owner request is not prescribing authorization. Handle lost medication, early requests, overdue monitoring, unavailable stock and uncollected items.

**Complete when:** The requester receives a clear next step and no medicine is supplied against an unapproved or invalid request.

**Relevant evidence:** [S05, S33].

### F15. Vaccination and preventive care

**Area:** Clinical | **Enablement:** Core

**Lead:** Veterinarian and locally authorized team

**Trigger:** Prevention is due, requested or reviewed.

1. Review age, lifestyle, geography, travel and prior records
2. Clinician selects appropriate prevention
3. Explain and authorize
4. Administer or record verified external care
5. Capture product, batch, expiry, site, route and person
6. Issue certificate
7. Set individualized next review/due date

**Essential information:** Prevention plan, evidence source, administration facts, lot traceability, reaction history, next due basis.

**Exception paths:** Unknown history, product shortage, changed risk, previous reaction and declined/deferred care require supported paths. Imported reminders should not be blindly duplicated.

**Complete when:** The record shows what occurred and why the next reminder is due; the plan remains clinician-editable.

**Relevant evidence:** [S02].

### F16. Chronic disease and specialty care episodes

**Area:** Clinical | **Enablement:** Core

**Lead:** Responsible clinician and care team

**Trigger:** A long-term or recurring condition requires ongoing care.

1. Create episode and goals
2. Agree treatment and monitoring with the client
3. Schedule tests and check-ins
4. Collect clinician-reviewed observations
5. Review response, adherence and side effects
6. Adjust plan
7. Maintain continuing follow-up or close/resolved status

**Essential information:** Problem/episode links, goals, care plan versions, monitoring dates, symptom/weight trends and responsible clinician.

**Exception paths:** New deterioration routes to urgent assessment. Missed reviews, affordability constraints and inability to administer treatment need an explicit revised plan.

**Complete when:** Every active plan has a review owner and date; related visits remain connected without copying old findings.

**Relevant evidence:** [S03, S12].

### F17. Surgery, anesthesia and recovery

**Area:** Hospital | **Enablement:** Hospital

**Lead:** Surgeon, anesthetic lead and nursing team

**Trigger:** A procedure is planned or urgently required.

1. Approve plan and consent limits
2. Reserve people, equipment and recovery capacity
3. Admit and confirm identity/procedure
4. Complete clinician-approved preparation and anesthesia plan
5. Record procedure, medicines and monitoring
6. Handover to recovery
7. Assess readiness and discharge/transfer
8. Arrange follow-up

**Essential information:** Preassessment, procedure/site, consent version, monitor record, event times, implants/batches, complications and recovery observations.

**Exception paths:** Changed findings, delayed recovery, cancelled surgery, equipment failure, unavailable owner and overnight transfer have explicit responsibilities and escalation.

**Complete when:** Procedure, anesthesia, recovery and home-care handoffs are complete with all remaining tasks owned.

**Relevant evidence:** [S06, S03].

### F18. Dentistry and treatment changes

**Area:** Hospital | **Enablement:** Hospital

**Lead:** Veterinarian and dental/anesthesia team

**Trigger:** Dental assessment or a dental procedure is needed.

1. Assess and explain likely options
2. Agree estimate and contingency limits
3. Follow admission/anesthesia pathway
4. Chart tooth-level findings and imaging
5. Seek added authorization when required
6. Record performed, declined and deferred treatment
7. Complete recovery and home plan
8. Schedule review

**Essential information:** Species-specific dental chart, tooth identifiers, findings, images, recommended/performed procedures and consent changes.

**Exception paths:** Discoveries after anesthetized assessment can change treatment. Keep future recommendations distinct from completed work and charges.

**Complete when:** Dental findings, decisions, actual treatment and future care are clear to the owner and next clinician.

**Relevant evidence:** [S07, S06].

### F19. Emergency presentation and transfer

**Area:** Hospital | **Enablement:** Core escalation; full ER module for hospitals

**Lead:** Triage clinician and emergency team

**Trigger:** An urgent animal arrives or a remote request indicates an emergency.

1. Create minimal reliable case identity
2. Clinically triage and allocate responsibility
3. Begin necessary authorized stabilization
4. Obtain additional history and consent as feasible
5. Reassess and update client
6. Admit, discharge or arrange receiving facility
7. Confirm transfer handover

**Essential information:** Triage and reassessment, responsible clinician, emergency authorization basis, treatment timeline and receiving-team acceptance.

**Exception paths:** Unknown owner, no beds, contagious risk and owner unreachable need local protocols. Administrative or payment form completeness must not obstruct necessary urgent care.

**Complete when:** Clinical responsibility is explicit throughout; transfer closes only after the receiving service accepts the handover.

**Relevant evidence:** [S01, S03].

### F20. Hospital admission and timed nursing care

**Area:** Hospital | **Enablement:** Hospital

**Lead:** Attending vet and nursing lead

**Trigger:** A patient needs ongoing inpatient care.

1. Admit and allocate ward/bed
2. Create time-specific treatment and monitoring orders
3. Assign work to qualified staff
4. Record given, held, missed or discontinued actions at actual times
5. Monitor trends and escalate changes
6. Update plan prospectively
7. Prepare discharge or transfer

**Essential information:** Location, acuity, order versions, administration records, observations, nutrition/output where indicated and author.

**Exception paths:** Order changes must not rewrite past doses. PRN tasks need indication and review rules. Late documentation records both event time and entry time.

**Complete when:** Every due intervention has a status and owner; interruptions and missed care are visible for review.

**Relevant evidence:** [S01, S14].

### F21. Rounds, shift handover and absence coverage

**Area:** Hospital | **Enablement:** Hospital; result coverage is Core

**Lead:** Outgoing and incoming clinical leads

**Trigger:** A shift ends, clinician is absent or care transfers.

1. Prepare active problems and current plan
2. List recent changes, pending results and next due tasks
3. Highlight escalation thresholds and owner commitments
4. Assign incoming clinician/team
5. Obtain acknowledgment
6. Redirect tasks and critical notifications
7. Record unresolved issues

**Essential information:** Handover snapshot, author/recipient, outstanding tasks, current orders, consent limits and callback commitments.

**Exception paths:** Sending a message does not transfer responsibility. Unexpected staff absence uses defined backup; bedside care continues during record correction.

**Complete when:** The receiving team acknowledges responsibility and no task remains with unavailable staff.

**Relevant evidence:** [S01, S04].

### F22. Discharge, checkout and return precautions

**Area:** Clinical | **Enablement:** Core

**Lead:** Clinician/nurse then reception

**Trigger:** Care is complete enough for the animal to leave.

1. Clinician confirms readiness
2. Reconcile medicines and performed work
3. Prepare reviewed plain-language instructions
4. Explain warning signs and contact route
5. Book recheck and assign pending-result follow-up
6. Complete invoice/payment arrangements
7. Deliver documents through chosen channel

**Essential information:** Discharge authorization, medicine list, home-care instructions, pending results, next appointment and document delivery.

**Exception paths:** Clinical discharge, note signing, result closure and financial settlement remain separate. Offer paper and translation support and record unsuccessful delivery.

**Complete when:** The owner knows what to do next and whom to contact; all outstanding clinical work has an owner.

**Relevant evidence:** [S01, S03].

### F23. Referral, second opinion and return care

**Area:** Clinical | **Enablement:** Core

**Lead:** Referring and receiving clinicians

**Trigger:** Another service or opinion is needed.

1. Record question, urgency and client choice
2. Obtain appropriate sharing authority
3. Build relevant history/results/images package
4. Request acceptance and appointment
5. Transfer responsibility explicitly if appropriate
6. Receive specialist report
7. Reconcile plan and medicines
8. Assign continuing care

**Essential information:** Referral reason, package version, recipient, urgency, acceptance, appointment, report and responsibility status.

**Exception paths:** Rejected referral, unavailable specialty, missing records or client nonattendance triggers a fallback. Sending a referral alone is not completion.

**Complete when:** Both client and clinicians know who owns care and the returned plan is acted on.

**Relevant evidence:** [S04, S14].

### F24. Teletriage, remote consultation and follow-up

**Area:** Access | **Enablement:** Regional

**Lead:** Licensed veterinarian and reception

**Trigger:** A client requests remote veterinary help.

1. Identify current animal location and requested service
2. Assess urgency
3. Check clinician authority, relationship evidence and local rules
4. Decide whether remote assessment is suitable
5. Capture consent, limits and contact fallback
6. Conduct and document service
7. Evaluate prescribing separately
8. Arrange local follow-up or examination

**Essential information:** Service class, animal location, licenses, examination evidence, rule version, consent, assessment and emergency provision.

**Exception paths:** Emergency, insufficient information, failed connection, cross-border location or prescription restrictions route to a concrete in-person option. Exceptions require a supported legal basis.

**Complete when:** The remote service is accurately classified and the client has an executable next step.

**Relevant evidence:** [S05, S24, S25, S26, S27, S30, S33].

### F25. Travel, microchips and health certification

**Area:** Regional | **Enablement:** Regional

**Lead:** Authorized veterinarian and travel coordinator

**Trigger:** An animal will move across a controlled boundary.

1. Capture origin, destination, transit, purpose and dates
2. Verify current route/species rules
3. Confirm identity and vaccination chronology
4. Schedule tests/treatments and deadlines
5. Prepare correct form version
6. Obtain authorized signature and official endorsement where required
7. Track acceptance and give owner checklist

**Essential information:** Chip/passport, route/date, official requirement source/version, test history, issuer authority and endorsement status.

**Exception paths:** Changed destination/date, mismatched chip or missing official endorsement stops automatic completion. A generated PDF is not proof of an officially issued certificate.

**Complete when:** Required documents and official statuses are checked, with outstanding requirements clearly visible.

**Relevant evidence:** [S31, S09].

### F26. Palliative care, euthanasia, death and aftercare

**Area:** Clinical | **Enablement:** Core

**Lead:** Veterinarian and designated support staff

**Trigger:** End-of-life care is discussed or death is confirmed.

1. Discuss goals and available options
2. Verify relevant decision authority
3. Record consent and supportive appointment preferences
4. Document care and confirmed death when applicable
5. Arrange aftercare and custody tracking
6. Update status
7. Suppress inappropriate queued reminders
8. Offer agreed bereavement contact

**Essential information:** Goals, authority, care/consent record, event time, aftercare identity chain, communication preferences and retained history.

**Exception paths:** Death outside the clinic needs verification status. Suppress messages for that animal while preserving other household animals, valid financial records and sensitive contact choices.

**Complete when:** Care and aftercare responsibilities are fulfilled and routine deceased-animal reminders cannot send.

**Relevant evidence:** [S03, S04].

### F27. Infection precautions, isolation and public-health escalation

**Area:** Clinical | **Enablement:** Core basics; Hospital expansion

**Lead:** Clinical lead and infection-control coordinator

**Trigger:** Infectious risk is identified or an exposure occurs.

1. Record risk and route to clinical assessment
2. Allocate appropriate entry/room/isolation
3. Apply approved precautions
4. Track relevant contacts, equipment and cleaning
5. Evaluate testing/reporting obligations
6. Manage discharge instructions
7. Review exposure and clear precautions when authorized

**Essential information:** Risk status, isolation location, responsible clinician, exposure dates, cleaning tasks and authorized reporting status.

**Exception paths:** A suspicion is distinct from a confirmed diagnosis. Limit unnecessary personal disclosure and require authorized review before external notifications.

**Complete when:** Risk controls and required follow-up are assigned, visible and auditable; released rooms have a documented readiness status.

### F28. Farm, herd/flock care and food-chain restrictions

**Area:** Specialty | **Enablement:** Specialty

**Lead:** Production-animal veterinarian and farm team

**Trigger:** A farm visit, herd-health program or group treatment occurs.

1. Identify farm/premises and group membership
2. Assess group and individuals as needed
3. Agree health/treatment plan
4. Authorize medicine and trace batch
5. Record actual animal/group administrations
6. Apply clinician-approved withdrawal/restriction basis
7. Give farmer instructions
8. Track review and restriction release

**Essential information:** Premises, animal/group IDs, membership at treatment time, counts, product and dose facts, food product, withdrawal basis and end time.

**Exception paths:** Group membership changes, multiple withdrawal periods, off-label use, unknown status and mortality need traceability. No generic guessed withdrawal interval; some restrictions are permanent.

**Complete when:** Affected animals and products remain identifiable and restriction decisions are explainable.

**Relevant evidence:** [S08, S35].

### F29. Equine and mobile field visits

**Area:** Specialty | **Enablement:** Specialty

**Lead:** Equine/mobile veterinarian

**Trigger:** Care is delivered at a stable or field location.

1. Book location and travel resources
2. Identify horse and owner/trainer authority
3. Verify relevant passport and food-chain status
4. Preload permitted records and vehicle stock
5. Examine and record field care
6. Capture approvals and actual medicine use
7. Deliver instructions
8. Synchronize and reconcile
9. Schedule review

**Essential information:** Stable/visit location, horse identity, trainer/owner/payer relationships, passport status, field records and vehicle stock.

**Exception paths:** Weak connectivity, multiple horses per stop, competition requirements and status uncertainty need explicit handling. Competition restrictions require maintained specialist references.

**Complete when:** Each horse has its own care record and actual field events reconcile without duplicates.

**Relevant evidence:** [S09].

### F30. Shelter, rescue, foster and adoption

**Area:** Specialty | **Enablement:** Specialty

**Lead:** Shelter clinical and operations teams

**Trigger:** An animal enters a shelter/rescue program.

1. Assign intake identity and custody
2. Screen clinical/isolation needs
3. Allocate housing or foster
4. Create individual and population care plan
5. Track daily care and movements
6. Perform authorized clinical work
7. Assess discharge/adoption readiness
8. Transfer appropriate records and portal authority

**Essential information:** Origin, legal custody, intake date, housing/foster locations, status/outcome, individual medical record and population measures.

**Exception paths:** Unknown history, reclaim holds, outbreak, foster transfer and adoption return must preserve identity and authority. Adoption must not expose former carers personal data.

**Complete when:** The animal location, custodian, care needs and outcome are consistently recorded.

**Relevant evidence:** [S10, S04].

### F31. Exotic, wildlife, zoo and aquatic specialist care

**Area:** Specialty | **Enablement:** Specialty; validate per segment

**Lead:** Specialist veterinarian and authorized keeper

**Trigger:** A nonstandard species or managed population needs care.

1. Identify species, individual/population and legal custodian
2. Capture relevant husbandry and environmental history
3. Apply validated specialty assessment/template
4. Plan diagnostics and care
5. Record interventions and environmental changes
6. Arrange monitoring and transfer/reporting if required

**Essential information:** Taxonomy, group identity where applicable, husbandry, diet, environment, provenance, relevant permits and validated unit/reference data.

**Exception paths:** Dog/cat templates, reference ranges and drug defaults must not silently apply. Wildlife release, conservation restrictions and aquatic withdrawal logic need separate specialist validation.

**Complete when:** The enabled species workflow has a clinical owner and validated content; unsupported species pathways remain explicitly out of scope.

### F32. Reproduction, breeding and neonatal episodes

**Area:** Specialty | **Enablement:** Specialty

**Lead:** Veterinarian and breeding/farm team

**Trigger:** A reproductive assessment or breeding episode begins.

1. Identify dam/sire and relevant authority
2. Record reproductive history and goals
3. Create examination/procedure plan
4. Track clinician-selected events and observations
5. Link pregnancy, birth and offspring records
6. Record complications and outcomes
7. Schedule maternal/neonatal reviews

**Essential information:** Pedigree links where appropriate, reproductive episode, dates, findings, consent and offspring identities.

**Exception paths:** Uncertain parentage, pregnancy loss, urgent complications and changing ownership need specific handling. Scheduling support must not become unreviewed breeding or treatment advice.

**Complete when:** Related animals and episode outcomes are traceable without duplicating unrelated clinical records.

### F33. Rehabilitation, nutrition and behavioral care

**Area:** Specialty | **Enablement:** Specialty

**Lead:** Appropriately qualified clinical team

**Trigger:** A patient needs a course of supportive care.

1. Assess and set agreed goals
2. Record baseline measures and relevant risks
3. Define permitted interventions and home activities
4. Schedule sessions
5. Record progress and owner feedback
6. Clinically review new symptoms
7. Adjust or complete the plan

**Essential information:** Goals, session notes, outcome measures, home instructions, clinician review and plan version.

**Exception paths:** Pain, deterioration, poor tolerance or inability to perform home activities routes to reassessment. Distinguish owner-reported progress from observed findings.

**Complete when:** The client can follow the plan and the team can compare outcomes against the recorded baseline.

### F34. Purchasing and goods receipt

**Area:** Operations | **Enablement:** Core

**Lead:** Stock controller and purchasing approver

**Trigger:** Stock needs replenishment.

1. Review demand, stock, expiry and open orders
2. Select supplier and approve purchase
3. Submit order
4. Receive actual quantities with batch/expiry
5. Handle partial delivery and discrepancies
6. Post stock movement and cost
7. Match supplier invoice
8. Export/post accounting record

**Essential information:** Supplier, purchase order, received lines, pack conversion, batch/expiry, location, costs and supplier invoice reference.

**Exception paths:** Backorders, damaged stock, price differences and mismatched pack sizes must remain visible. Receipt of a box must not be confused with receipt of one clinical dose.

**Complete when:** Physical receipt, inventory and payable records reconcile; remaining quantities stay open.

**Relevant evidence:** [S13, S14].

### F35. Stock usage, transfers and reconciliation

**Area:** Operations | **Enablement:** Core

**Lead:** Dispensing/nursing team and stock controller

**Trigger:** A product is used, supplied, returned or moved.

1. Select actual stock location and batch
2. Record authorized use/supply
3. Convert pack and clinical units
4. Post immutable stock movement and any required controlled-drug register
5. Link clinical event and charge proposal
6. Transfer with dispatch/receipt confirmation
7. Reconcile balances and escalate discrepancies

**Essential information:** Movement type, source/destination, unit conversion, batch, event ID, actor and adjustment reason.

**Exception paths:** Waste, partial bottles, returns and negative stock need policies. Controlled-drug running balances, witnessed wastage and adjustments follow local rules. Retries never deduct twice; returns are not automatically saleable.

**Complete when:** The movement ledger explains the stock balance and links usage to actual care.

**Relevant evidence:** [S13, S14].

### F36. Expiry, product recall and cold-chain exceptions

**Area:** Operations | **Enablement:** Core

**Lead:** Stock controller and clinical lead

**Trigger:** Stock expires, a recall arrives or storage limits are breached.

1. Identify affected product/batches
2. Quarantine remaining stock
3. Trace supplied/administered quantities and patients
4. Clinically assess required contact/action
5. Record owner communication and replacement plans
6. Arrange approved disposal/return
7. Reconcile quantities and close incident

**Essential information:** Recall notice, batch, expiry, temperature excursion evidence, quarantine state, affected events and disposal records.

**Exception paths:** Recall can include previously dispensed stock across branches. Preserve batch traceability even after invoice closure or animal death.

**Complete when:** Affected stock cannot be selected for new supply and each required patient action has an owner.

**Relevant evidence:** [S02, S29].

### F37. Invoices, tax documents and adjustments

**Area:** Finance | **Enablement:** Core with country fiscal connector

**Lead:** Reception/billing team

**Trigger:** Actual services, supplies or contract charges become billable.

1. Review charge proposals against actual events and agreed estimate
2. Apply relevant payer/plan rules
3. Calculate local line taxes and rounding
4. Review discrepancies and authorized discounts
5. Issue numbered invoice/fiscal document
6. Deliver receipt/document
7. Correct through an auditable adjustment or credit process

**Essential information:** Legal entity, patient/episode links, priced line/version, currency, tax classification, fiscal ID, approval and credits.

**Exception paths:** Estimate approval is not evidence of performance. Multi-animal household bills preserve animal-level clinical lines. Local service and product tax rules require separate mappings.

**Complete when:** The issued document is reconciled and corrections preserve original history.

**Relevant evidence:** [S14, S17].

### F38. Deposits, payments, refunds and receivables

**Area:** Finance | **Enablement:** Core

**Lead:** Cashier and authorized finance staff

**Trigger:** A balance is collected, refunded or managed on account.

1. Identify account and invoice allocations
2. Apply deposit or collect payment
3. Receive authoritative provider/cash confirmation
4. Allocate once and issue receipt
5. Reconcile settlement
6. Manage failed or partial payment
7. Process approved refund/credit or account follow-up

**Essential information:** Payment intent, provider reference, idempotency key, tender, payer allocation, settlement and refund reasons.

**Exception paths:** Timeout does not prove failure. Check transaction state before retrying. Support split payer/tender and keep clinical discharge separate from debt status.

**Complete when:** Every received amount has one ledger entry and allocation; refunds and outstanding balances are traceable.

### F39. Pet insurance and sponsored-care claims

**Area:** Finance | **Enablement:** Regional/Optional

**Lead:** Claims coordinator and client

**Trigger:** An insured or sponsored animal has a claimable visit.

1. Capture policy and claimant authority
2. Record relevant condition/date evidence
3. Prepare itemized bill and authorized records
4. Submit through available connector or give claim pack
5. Track insurer questions and decisions
6. Reconcile insurer and owner payments
7. Resolve appeal or remaining balance

**Essential information:** Policy, claimant, case/onset evidence, claim version, submitted amount, adjudicated amount and settlement.

**Exception paths:** Eligibility and estimate are not coverage guarantees. Direct claims depend on actual insurer arrangements. Protect previous-owner and unrelated personal data.

**Complete when:** Claim status and each party balance are explicit without altering signed clinical facts.

**Relevant evidence:** [S14, S04].

### F40. Wellness plans and subscriptions

**Area:** Finance | **Enablement:** Optional

**Lead:** Practice manager and client services

**Trigger:** A client enrolls in a preventive-service plan.

1. Explain inclusions, exclusions and terms
2. Obtain explicit enrollment/payment authorization
3. Create entitlement schedule
4. Apply benefits to delivered services
5. Monitor billing and use
6. Renew, change or cancel per agreed terms
7. Reconcile unused benefits and balances

**Essential information:** Plan version, entitlements, contract dates, authorization, recurring payment references and redemption events.

**Exception paths:** A preventive plan is distinct from insurance. Failed collection, transfer, cancellation and death need humane, explicit rules.

**Complete when:** The client can see what is included and each benefit is applied exactly once.

### F41. Messages, callbacks and preventive recalls

**Area:** Communication | **Enablement:** Core

**Lead:** Shared client-service team with clinical escalation

**Trigger:** A message arrives or a clinically approved follow-up is due.

1. Link communication to party/animal/case
2. Classify administrative versus clinical urgency
3. Assign responder and due time
4. Use approved channel and language
5. Record response or failed delivery
6. Escalate nonresponse when clinically needed
7. Close with outcome and next action

**Essential information:** Consent/channel preference, message type, business hours, assignee, delivery/response status and clinical escalation.

**Exception paths:** Service messages and marketing need separate preferences. A WhatsApp link alone does not capture a conversation. Check death/ownership/suppression state again at send time.

**Complete when:** Important communication is part of the record and no clinic message relies solely on a private staff phone.

**Relevant evidence:** [S15, S17, S36].

### F42. Multi-branch care and organization controls

**Area:** Operations | **Enablement:** Core foundations; group expansion

**Lead:** Branch and organization managers

**Trigger:** A patient receives care at another location in the organization.

1. Confirm organization/branch access and sharing basis
2. Open permitted longitudinal history
3. Select local clinicians, resources, prices and stock
4. Create branch encounter
5. Transfer care and stock separately if needed
6. Apply local fiscal rules
7. Consolidate reporting with branch drill-down

**Essential information:** Tenant, legal entity, branch, permitted sharing scope, local encounter, local inventory and organization reporting.

**Exception paths:** A corporate group is not automatically one legal entity. Separate businesses using the same SaaS cannot search each other patients without an authorized exchange.

**Complete when:** Clinical continuity works within the permitted scope and financial/stock responsibility remains local.

**Relevant evidence:** [S13, S20].

### F43. Boarding, grooming and retail

**Area:** Optional services | **Enablement:** Optional

**Lead:** Service team with veterinary escalation

**Trigger:** A nonclinical reservation or retail sale is requested.

1. Book suitable resource and eligibility checks
2. Record intake, belongings and care instructions
3. Assign service and daily-care tasks
4. Escalate health concerns into a clinical encounter
5. Record completed service/items
6. Verify collection authority
7. Reconcile consolidated bill and discharge

**Essential information:** Reservation, cage/resource, care/feeding instructions, belongings, authorized collector and clinical escalation link.

**Exception paths:** Medication administration follows authorized care instructions; grooming staff cannot create clinical prescriptions. Keep this module hidden where irrelevant.

**Complete when:** The animal and belongings are safely returned and actual services are recorded once.

### F44. Daily financial close and operational exceptions

**Area:** Operations | **Enablement:** Core

**Lead:** Practice manager and shift leads

**Trigger:** A day or shift ends.

1. Review unassigned clinical and administrative work
2. Assign coverage for outstanding items
3. Reconcile draft charges, issued invoices and payments
4. Close cash/settlement batches
5. Review failed messages and integrations
6. Confirm inventory exceptions
7. Record handover and next-day issues

**Essential information:** Exception queues, responsible staff, settlement totals, failed jobs and closure notes.

**Exception paths:** Daily close cannot erase open clinical follow-up. Corrections after close follow an auditable process; work is not marked done simply to clear a dashboard.

**Complete when:** Outstanding work is owned and the day financial totals reconcile.

### F45. Record access, sharing, ownership changes and privacy requests

**Area:** Governance | **Enablement:** Core

**Lead:** Authorized records/privacy staff and clinical lead

**Trigger:** Someone requests records or ownership/access changes.

1. Verify requester and purpose
2. Check authority and applicable retention
3. Select relevant records
4. Redact unrelated/previous-owner personal information
5. Authorize secure release
6. Update relationship and portal access when needed
7. Record delivery/audit
8. Process lawful amendment, export or deletion request separately

**Essential information:** Request, identity verification, relationship dates, scope, release package/version, retention class and legal hold.

**Exception paths:** Animal history should remain continuous without exposing a prior owner address or debt. Signed clinical facts change through addenda. Duplicate merge, archive and deletion are different actions.

**Complete when:** The right recipient receives the right information and access changes are enforced across sessions and queued communications.

**Relevant evidence:** [S04, S28, S32].

### F46. Outage, field capture and synchronization

**Area:** Resilience | **Enablement:** Core continuity; full offline for field pack

**Lead:** Clinic incident lead and field clinician

**Trigger:** Connectivity or the main service becomes unavailable.

1. Show degraded/offline status
2. Use approved minimal cached records or paper continuity pack
3. Record authorized events with local unique IDs and actual times
4. Queue changes visibly
5. Reconnect and validate identity, permissions and conflicts
6. Reconcile medicines, stock, payments and notes
7. Confirm completion to staff

**Essential information:** Device, sync cursor, local event ID, actual/entry/server times, stale-data markers and reconciliation outcome.

**Exception paths:** Never silently overwrite a signed note or replay a payment/dispense twice. If inpatient offline coordination is unsupported, use the declared paper/edge workflow; do not claim safe multi-device offline operation.

**Complete when:** All captured events reconcile once and unresolved conflicts have a named owner.

### F47. Adverse events, incidents, complaints and welfare concerns

**Area:** Governance | **Enablement:** Core

**Lead:** Clinical lead and authorized incident officer

**Trigger:** A clinical incident, client complaint or welfare concern is raised.

1. Address immediate animal/team needs
2. Record factual event and relevant source records
3. Assign investigator and communication owner
4. Assess required external reporting
5. Preserve evidence and confidentiality
6. Agree corrective action
7. Review completion and learning

**Essential information:** Incident type, factual timeline, products/events, responsible reviewer, contact log and action status.

**Exception paths:** Support medicine reactions, wrong-patient risk, staff injury, exposure and suspected abuse without automatically making legal accusations or publishing private information.

**Complete when:** Actions are completed and original records remain traceable; learning is separated from punitive productivity scoring.

### F48. Staffing, facilities and equipment readiness

**Area:** Operations | **Enablement:** Core resources; Hospital expansion

**Lead:** Practice manager and clinical leads

**Trigger:** Rosters, rooms or equipment change availability.

1. Define service skills and supervision requirements
2. Build rota with coverage and breaks
3. Allocate rooms/equipment
4. Track maintenance, cleaning and readiness
5. Prevent bookings into unavailable resources
6. Activate backup coverage for absence/failure
7. Review capacity and overtime

**Essential information:** Staff skills/credentials, work hours, room state, equipment readiness, scheduled maintenance and backup.

**Exception paths:** A booked veterinarian alone does not make a procedure feasible. Account for nursing, anesthesia monitoring, recovery and physical resource capacity.

**Complete when:** Available slots reflect the whole required team and equipment, with workable absence coverage.

**Relevant evidence:** [S01, S06].

### F49. Platform support, access and recovery

**Area:** Resilience | **Enablement:** Core

**Lead:** Platform operations and clinic administrator

**Trigger:** Access issues, faults, security events or recovery needs occur.

1. Authenticate individual users and apply least privilege
2. Monitor errors and service health
3. Receive support case with safe diagnostic context
4. Obtain scoped support access where needed
5. Repair or recover using tested procedures
6. Verify clinical/financial consistency
7. Record access and outcome

**Essential information:** Audit events, temporary support permission, incident record, backup/recovery evidence and tenant boundaries.

**Exception paths:** Avoid shared staff logins and unrestricted support impersonation. Tenant isolation must cover APIs, files, caches, search, exports, realtime channels and AI indexes.

**Complete when:** Service is restored with traceable access and reconciled data; recovery promises match tested capability.

**Relevant evidence:** [S20, S28].

### F50. Clinical quality, workload and outcome improvement

**Area:** Governance | **Enablement:** Core basic measures; advanced analytics later

**Lead:** Clinical director, staff representatives and product team

**Trigger:** The practice reviews care quality or product usability.

1. Agree clinically meaningful measures and privacy basis
2. Build validated definitions
3. Review workload, safety and owner experience with finance
4. Investigate outliers in context
5. Select a small improvement
6. Test change with affected roles
7. Reassess and retain/revise the change

**Essential information:** Metric definition, denominator, data provenance, access scope, baseline, target and review decision.

**Exception paths:** Do not rank clinicians solely by speed, revenue or treatment acceptance. Separate consented research use from routine operations; aggregated data can still reveal small groups.

**Complete when:** The team sees measurable improvement without worsened care quality, alert burden or after-hours work.

**Relevant evidence:** [S01, S11, S12].


## 16. Decisions to resolve before estimating development

Choose the first practice segment and jurisdiction; new platform versus extension of the existing veterinary/Odoo work; pilot clinics and clinical sponsor; supported species; required lab/payment/fiscal interfaces; migration data; actual offline requirement; and who owns ongoing clinical/legal content maintenance.

This research has not established vendor contract/API access, migration quality, market willingness to pay, hands-on competitor usability, or production legal readiness for every country. Japan, China, South Korea, the rest of Latin America and Africa, and other unlisted markets need additional local research. Specialist domains such as zoo, wildlife and aquaculture need dedicated clinical design rather than inheriting companion-animal defaults.

The strongest initial product promise is a complete, dependable daily workflow for explicitly supported practices and countries, with a repeatable expansion process. Validate the clinician's day and the owner's understanding before adding more screens.

## 17. Source register

Primary sources reviewed on 13 December 2026. Regulations and operational guidance can change; recheck the authoritative text at launch and when a policy pack changes. Vendor entries describe published capabilities only. Survey limitations are stated in the relevant sections.

### S01. AAHA: standardized team workflow

**Type:** Professional guideline

Role delegation and clinical handoffs; local scope of practice still governs.

[Open source](https://www.aaha.org/resources/2023-aaha-technician-utilization-guidelines/standardized-workflow-for-optimal-utilization-table-5-2/)

### S02. WSAVA: 2024 vaccination guidelines

**Type:** Professional guideline

Risk-based prevention and vaccination documentation; not one worldwide schedule.

[Open source](https://wsava.org/global-guidelines/vaccination-guidelines/)

### S03. RCVS: communication and consent

**Type:** UK regulator guidance

Authority, treatment choices, risks, financial limits and consent.

[Open source](https://www.rcvs.org.uk/veterinary-professionals/conduct-and-guidance/supporting-guidance/11-communication-and-consent)

### S04. RCVS: clinical and client records

**Type:** UK regulator guidance

Continuity, amendments, previous-owner data and retention.

[Open source](https://www.rcvs.org.uk/veterinary-professionals/conduct-and-guidance/supporting-guidance/13-clinical-and-client-records)

### S05. FDA: VCPR, prescribing and telemedicine

**Type:** US federal regulator explanation

Federal VCPR applies to extra-label use and VFDs; state requirements also matter.

[Open source](https://www.fda.gov/animal-veterinary/product-safety-information/veterinarian-client-patient-relationships-prescribingdispensing-animal-drugs-and-telemedicine)

### S06. AAHA: anesthesia and monitoring

**Type:** Professional guideline

Assessment, preparation, procedure, recovery and return-home continuum.

[Open source](https://www.aaha.org/resources/2020-aaha-anesthesia-and-monitoring-guidelines-for-dogs-and-cats/)

### S07. AAHA: dental procedure considerations

**Type:** Professional guideline

Record findings, recommended, performed and declined treatment.

[Open source](https://www.aaha.org/resources/2019-aaha-dental-care-guidelines-for-dogs-and-cats/considerations/)

### S08. FDA: extra-label drug use

**Type:** US federal regulator explanation

Food-animal treatment identification and withdrawal requirements.

[Open source](https://www.fda.gov/animal-veterinary/resources-you/ins-and-outs-extra-label-drug-use-animals-resource-veterinarians)

### S09. UK VMD: horse medicines and records

**Type:** UK government guidance

Passport and food-chain status affect medicine decisions.

[Open source](https://www.gov.uk/guidance/horse-medicines-and-record-keeping-requirements)

### S10. Association of Shelter Veterinarians: standards of care

**Type:** Professional guideline

Shelter, foster and population-care contexts.

[Open source](https://www.sheltervet.org/guidelines-for-standards-of-care-in-animal-shelters)

### S11. FVE: administrative burden survey

**Type:** Professional association survey

Small survey of 75 vets; useful direction, not a representative global estimate.

[Open source](https://fve.org/understanding-the-growing-administrative-burden-in-veterinary-practice/)

### S12. Groves et al.: client decision-making preferences

**Type:** Primary research abstract

1,614 responses; sample mostly female, Canadian and financially stable; limited global generalizability.

[Open source](https://pubmed.ncbi.nlm.nih.gov/39326456/)

### S13. ezyVet: features

**Type:** Official vendor description

Published clinical, diagnostic, stock and multi-site capabilities; not an independent benchmark.

[Open source](https://www.ezyvet.com/features)

### S14. Provet: features

**Type:** Official vendor description

Published triage, treatment, diagnostic, estimate, payment and insurance workflows.

[Open source](https://www.provet.com/product/features)

### S15. Digitail: Flowboard manual

**Type:** Official product documentation

Operational visit board, role views and reversal actions.

[Open source](https://help.digitail.io/en/articles/16101384-manage-visits-with-the-flowboard)

### S16. Vetspire: unmatched diagnostic results

**Type:** Official product documentation

Integration exceptions need a matching queue and a human review path.

[Open source](https://manual.vetspire.com/vetspire-user-manual/ok/commercial/orphaned-lab-results)

### S17. SimplesVet: veterinary clinic software

**Type:** Official vendor description

Brazilian workflow example: owner communications, inpatient care and fiscal documents.

[Open source](https://simples.vet/clinica-veterinaria/)

### S18. IDEXX Neo: features

**Type:** Official vendor description

Daily dashboard, callbacks, diagnostic tasks and patient search.

[Open source](https://software.idexx.com/products/neo/features)

### S19. W3C: WCAG 2.2

**Type:** Technical standard

Accessibility target, including keyboard, redundant entry and accessible authentication.

[Open source](https://www.w3.org/TR/WCAG22/)

### S20. PostgreSQL: row security policies

**Type:** Official technical documentation

RLS is useful defense in depth; table owners and bypass roles require special attention.

[Open source](https://www.postgresql.org/docs/17/ddl-rowsecurity.html)

### S21. VeNom Coding Group

**Type:** Terminology maintainer

Veterinary terms for complaints, diagnoses, procedures and administrative reasons; review terms of use.

[Open source](https://venomcoding.org/)

### S22. Virginia Tech: VetSCT

**Type:** Terminology maintainer

Veterinary extension of SNOMED CT; underlying SNOMED licensing still applies.

[Open source](https://vtsl.vetmed.vt.edu/extension/)

### S23. EU Regulation 2019/6

**Type:** Legislation

Article 105 prescription requirements and five-day antimicrobial prescription validity; national overlays matter.

[Open source](https://eur-lex.europa.eu/eli/reg/2019/6/oj)

### S24. NITI Aayog: telemedicine for livestock

**Type:** Indian government advisory

Explicitly advisory; not blanket legal permission for all pet telemedicine.

[Open source](https://www.niti.gov.in/sites/default/files/2023-07/Telemedicine-for-Livestock-Health_Inside%20Report_18072023.pdf)

### S25. Queensland veterinary telemedicine guidance

**Type:** State regulator guidance

Registration, premises, consent, adequate information and continuity of care.

[Open source](https://www.vsb.qld.gov.au/for-vets/guidelines-and-policies/guidelines/veterinary-telemedicine)

### S26. CFMV Resolution 1465/2022

**Type:** Brazilian professional regulation

Different telehealth service classes, prior relationship and emergency restrictions.

[Open source](https://manual.cfmv.gov.br/arquivos/resolucao/1465.pdf)

### S27. AVS/SVA veterinary telehealth guidance

**Type:** Singapore professional guidance

VCPR review, in-person evidence and service responsibilities.

[Open source](https://isomer-user-content.by.gov.sg/30/885ab039-da0f-4cde-9235-1e4c24f03914/Veterinary%20Telehealth%20Guidelines_final.pdf)

### S28. SAVC: rules relating to veterinary professions

**Type:** South African professional rules

Rule 6: records, relevant retention, daily backups and dated supplements.

[Open source](https://savc.org.za/wp-content/uploads/2026/02/Rules-Update-9-December-2022.pdf)

### S29. MOCCAE Resolution 27/2026

**Type:** UAE ministerial resolution

Electronic case and controlled-drug registers, numbered prescriptions and specified retention; official indexed PDF text reviewed.

[Open source](https://www.moccae.gov.ae/assets/download/c246a0e6/Ministerial%20Resolution%20No.%2027%20of%202026%20Concerning%20the%20Health%20and%20Technical%20Requirements%20for%20Veterinary%20Establishments%20.pdf.aspx)

### S30. College of Veterinarians of Ontario: telemedicine

**Type:** Provincial professional standard

Relationship, prescribing, facility and availability conditions, including limited virtual-exam prescribing provisions.

[Open source](https://www.cvo.org/standards/telemedicine)

### S31. Singapore AVS: importing dogs and cats

**Type:** Government operational guidance

Microchip linkage and origin-dependent travel requirements; recheck per trip.

[Open source](https://avs.nparks.gov.sg/pets/importing-exporting-a-pet/import/dogs-and-cats/)

### S32. MeitY: DPDP Rules 2025 Gazette

**Type:** Indian legislation notification

Rules have phased commencement, not one simultaneous effective date.

[Open source](https://www.meity.gov.in/static/uploads/2025/11/53450e6e5dc0bfa85ebd78686cadad39.pdf)

### S33. RCVS: under-care guidance

**Type:** UK regulator guidance

Clinical assessment and in-person/continuity requirements differ by medicine and situation.

[Open source](https://www.rcvs.org.uk/about-us/our-policies/under-care-guidance)

### S34. Covetrus Pulse

**Type:** Official vendor description

Connected practice communications, scheduling, stock and prescription tools.

[Open source](https://covetrus.com/covetrus-platform/workflow-and-productivity-tools/covetrus-pulse/)

### S35. WOAH: animal identification and traceability

**Type:** International animal-health standard

Identification and traceability for animal and production contexts.

[Open source](https://www.woah.org/fileadmin/Home/eng/Health_standards/tahc/2024/en_chapitre_ident_traceability.htm)

### S36. SimplesVet: WhatsApp Web conversations

**Type:** Official product documentation

Opening WhatsApp Web does not by itself store the conversation in the clinical platform.

[Open source](https://suporte.simples.vet/pt-BR/articles/9858839-como-iniciar-conversa-com-o-tutor-no-whatsapp-web-pelo-simplesvet)

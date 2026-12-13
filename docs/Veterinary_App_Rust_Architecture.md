# Veterinary App — Rust Architecture

**Recommended implementation baseline for Albatrose**  
**Version 2.0 — Rust backend selection — 13 December 2026**

This Rust revision supersedes the backend technology choices in Architecture v1.0 and complements the Global Veterinary App Blueprint. The clinical module ownership, tenancy, country policies and regional deployment model remain applicable. It assumes a standalone commercial SaaS product serving independent veterinary clinics and groups, initially in India and selected Gulf markets, with a path to other countries. It is a design recommendation, not a measured capacity result. Actual country enablement, hosting locations and clinical policies must match the launch customers.

## 1. Architecture decision

Build a **multi-tenant modular Rust monolith using Axum and Tokio, a separately deployed Rust worker, an Angular staff application, an Angular owner portal, and PostgreSQL**. Repeat this deployment in additional regions when customer, operational or regulatory requirements justify it. Keep one application codebase and versioned country policies.

A modular monolith is one backend application with explicit business boundaries. It can run as several identical API instances behind a load balancer. The deployment unit and the internal code organization are different decisions; Microsoft documents that a monolithic deployment can still have separated layers and horizontal scaling. [A01]

The three primary deployable applications are the staff web application, owner web application and Rust API. A fourth deployment, the worker, handles background tasks. The API and worker reuse business modules and contracts; they do not contain independently invented versions of clinical rules.

Use a small control plane for tenant onboarding, subscriptions, deployment assignments and configuration administration. Keep clinical and business records in regional data planes. A repeated regional application and its infrastructure is a deployment stamp. Microsoft describes this pattern for independently deployed tenant groups, geographic placement and dedicated customer environments. [A02]

### Why select Rust for this product

The earlier .NET choice prioritized the developer's established stack. For a new product with a deliberate commitment to Rust, Rust can own the primary business backend. This is a technology selection within the same architecture; it does not require turning the modules into network services.

Rust's ownership system provides memory-safety guarantees without requiring a garbage collector. Use that control over ownership and allocation to build predictable services, while still measuring the actual workload. The language does not guarantee zero leaks, low RAM, a specific latency or a fixed number of users. [A11]

Use distinct types for identities, money, measurements and validated state transitions. For example, an AnimalId should be distinguishable from an OwnerId, and signed clinical content should have an explicit amendment path. These types help express the model; they do not prove tenant authorization, dose correctness or clinical appropriateness.

The practical investment is maintaining asynchronous Rust and the required integrations. Validate the actual reporting renderer, Arabic documents, laboratory interfaces, payment/fiscal adapters and authentication integration. Choose well-supported components for those needs rather than assuming the language makes them automatic.

### Decisions to make now

- One security boundary per tenant; branches belong to a tenant and may have more restrictive permissions.
- One home deployment per clinical tenant initially. Support a dedicated database or stamp later without changing the product's clinical model.
- A single transactional PostgreSQL database per initial regional stamp, with schemas organized by business module.
- Relational records as the source of truth; selected JSONB for flexible templates and answers.
- Explicit clinical commands, durable background work, tenant-aware authorization and audit history.
- A responsive web product first. Add native mobile or site-local components when validated requirements justify them.

## 2. Runtime layout

```mermaid
flowchart TB
    Staff["Angular staff workspace"] --> Entry["HTTPS entry and tenant routing"]
    Owner["Angular owner portal"] --> Entry
    Entry --> Api["Regional Rust/Axum API and browser sessions"]
    subgraph Region["One regional deployment"]
        Api --> Db["PostgreSQL: business records and outbox"]
        Api --> Files["Private document and image storage"]
        Worker["Rust background workers"] -->|"Claim and complete jobs"| Db
        Worker --> Files
    end
    Worker --> External["Labs, payments, fiscal systems and messaging"]
    External -->|"Verified callbacks"| Api
    Api -->|"SSE or WebSocket updates"| Staff
```

Identity, secrets and monitoring are supporting services, omitted from the diagram for readability. The HTTP entry point resolves a clinic's deployment and routes traffic there. It must not forward clinical request bodies through an unsuitable geography merely because the entry point is global. Public static assets can use a CDN; authenticated clinical responses and private files require their own access and cache policies.

Keep the control plane off the routine consultation path. Regional services should have an approved local copy of tenant routing and policy metadata so that a temporary administration-service outage does not unnecessarily stop clinic operations. Authentication and permission enforcement still apply.

### Recommended stack

| Concern | Initial choice | Reason for this product |
| --- | --- | --- |
| Staff interface | Supported Angular release, feature routes, shared design system | Matches the team's skills and the dense workflows of reception, clinicians and pharmacy |
| Owner interface | Separate responsive Angular application sharing selected libraries | Smaller, simpler experience and separate release cadence |
| Backend | Stable Rust, Axum, Tokio and Tower middleware | Explicit domain types, asynchronous I/O and one modular business core |
| Persistence | PostgreSQL with SQLx | Direct SQL, explicit transactions and module-owned persistence |
| Complex reads | Purpose-built SQL or projections where measured | Fast queues, patient summaries and reports without loading whole entity graphs |
| Background processing | Separate Rust worker binary using durable database jobs/outbox initially | Retries and scheduling survive API restarts |
| Files | Private object storage | Documents, photos, attachments and generated PDFs outside ordinary database rows |
| Live updates | SSE for server updates; WebSocket when bidirectional interaction is needed | Queue, task and result notifications with authorized subscriptions and reconnect recovery |
| Identity | Established OpenID Connect provider | Centralized authentication, account recovery and MFA capabilities |
| Cache | Add a shared cache when justified; always tenant scoped | Avoid repeating expensive reference reads without making it authoritative clinical storage |
| Operations | Docker images, infrastructure as code, automated deployments, tracing and OpenTelemetry | Repeatable releases and correlated application diagnostics |

Axum provides HTTP routing, extractors and Tower middleware integration and is designed around Tokio and Hyper. That makes it a suitable starting point for the API host; clinical rules should remain in module use cases rather than being spread across handlers. [A12]

Pin a tested Rust toolchain and crate versions, commit the application lockfile, and maintain an upgrade policy. Select the minimum required crate features. This plan does not depend on a particular Angular or PostgreSQL major version.

## 3. Backend module boundaries

Each module owns its tables, commands, business rules and published contracts. Other modules call those contracts; they do not directly update its tables. Module boundaries do not require separate servers or databases.

| Module | Owns | Important boundary |
| --- | --- | --- |
| Identity and tenancy | Staff memberships, branch scopes, roles, credentials, tenant entitlements | Authentication does not itself establish permission to view a particular animal |
| Registry | People, organizations, animals, groups and time-bound relationships | Owner, carer, consenter and payer remain distinct |
| Scheduling | Appointments, staff/resource reservations, arrivals and queue | A booking is not a completed encounter |
| Clinical care | Encounters, observations, problem lists, drafts, signed notes, consents, actual care events | Signed content is amended through a traceable correction process |
| Diagnostics | Orders, specimens, incoming results, review and communication responsibilities | A result arriving is not equivalent to a result being reviewed |
| Medicines | Prescriptions, dispensing, administrations and professional authorization checks | A prescription, a dispensed item and an administered dose are different facts |
| Inventory | Product catalog mapping, locations, batches, expiry and stock movements | Stock ledger records reference real source events and support reversals |
| Finance | Estimates, charge items, invoices, payments, credits and allocations | Payment success does not determine whether clinical care happened |
| Tasks and communications | Work assignments, reminders, delivery attempts and escalation | A delivered message is not proof that an owner understood it |
| Documents and certificates | Versioned templates, rendered documents, signature evidence and issuance | A generated PDF is not automatically an officially endorsed certificate |
| Country policies and integrations | Effective-dated policy packs, adapters and external identifier mappings | Policy, language and hosting region are independent settings |
| Reporting | Operational read models, exports and aggregate reporting | Heavy reports must not monopolize consultation database capacity |

Optional hospitalization, surgery, dental, equine and herd capabilities extend the relevant modules. Do not put every species' fields on every consultation screen. Enable a capability and its validated workflow when a clinic needs it.

Keep one editable source of truth for each fact. For example, Medicines owns a medication administration; Clinical Care displays it in the encounter timeline through a reference or read projection. It must not maintain a second independently editable administration record.

### Internal organization

Inside a module, organize code around use cases such as `BookAppointment`, `RecordAdministration`, `ReviewResult`, `SignNote` and `IssueInvoice`. Separate domain rules from infrastructure and HTTP handling. A use case should make its authorization, transaction and side effects easy to identify.

Use module-owned SQLx persistence in the same regional database. For workflows requiring atomic changes across modules, begin one SQLx transaction and pass that transaction through the participating module functions. Queries in that operation must execute through the transaction; accidentally executing a query on the general PgPool does not enlist it in the open transaction. SQLx exposes explicit transaction commit and rollback operations. [A03]

Prefer SQLx query macros for stable queries where their schema checks are useful. Compile-time checking requires a suitable schema database or prepared offline metadata; dynamically constructed SQL still needs runtime validation and tests. CI should validate migrations and keep prepared query metadata consistent with the intended schema. [A13]

Use a shared application pool per database and process, with bounded connections. Do not open a new connection pool per request. Keep domain rules separate from Axum request types and SQLx row structures so the modules remain understandable and testable.

Keep a small shared foundation for identifiers, money/currency, clock abstraction, tenant context, result types and contract primitives. Do not turn it into a repository of every module's business logic.

## 4. Tenant, branch and regional boundaries

A tenant is the customer security and contractual boundary. An independent clinic may be one tenant. A veterinary group may be another tenant with several legal entities and branches. One doctor is not necessarily one tenant, and one branch does not automatically need its own database.

Recommended business structure: **tenant → legal entities → branches**, with staff memberships scoped to permitted entities and branches. Make the ownership of documents, invoices and stock locations explicit; different entities can have different numbering, currency and tax settings.

Start with shared tables inside each regional stamp. Every tenant-owned row has `tenant_id`. Use composite unique keys and foreign keys where appropriate to prevent a record belonging to tenant A from referencing tenant B's animal, encounter or invoice. Database primary IDs alone are insufficient to establish ownership.

Use PostgreSQL row-level security as additional enforcement, with an application role that neither owns the tables nor has superuser or BYPASSRLS privileges. PostgreSQL documents those bypass cases, so enabling RLS is not by itself a complete isolation design. Appropriate owner settings, explicit policies, application checks and isolation tests remain necessary. [A04]

Resolve tenant context from verified membership and trusted routing. Never accept an arbitrary client header as authority to select any tenant. All jobs, exports, file URLs, search results, SSE/WebSocket subscriptions, caches and AI retrieval operations must carry and validate the same tenant scope.

If using database settings for RLS, establish tenant context transaction-locally before every protected query and fail closed when it is absent. PostgreSQL SET LOCAL lasts only for the current transaction. Use parameter binding when setting a tenant value. Never assume session state has been cleared merely because a SQLx pooled connection was returned. [A05]

Test pool reuse across two tenants, missing tenant context, rolled-back transactions and background jobs. The session baseline must not retain a tenant-specific setting that can reappear after a transaction. A Rust type wrapper around tenant context is useful only when its construction is restricted to verified authorization paths.

### Regional expansion

| Deployment | What belongs there | When to introduce it |
| --- | --- | --- |
| Initial India deployment | Assigned tenants and their operational data | Indian pilot and subsequent customers, subject to their requirements |
| Selected Gulf deployment | Customers assigned to that hosting location | Actual latency, contracting, service availability and legal requirements justify it |
| Additional country or regional deployment | A separate assigned tenant group | Existing hosting is unsuitable or isolation/capacity requires another stamp |
| Dedicated enterprise deployment | A large or specially contracted customer | Contract, recovery, isolation or measured workload justifies the operating cost |

A UAE, Saudi, Qatar or other Arab customer is not automatically eligible for the same hosting decision. Equally, a separate physical deployment in every country is not an automatic requirement. Verify the actual arrangement, including backups, logs, support access and AI processing.

For a group that requires data in several jurisdictions, use linked regional tenant partitions and controlled exchanges or approved summaries. Do not assume a single group-wide synchronous database can satisfy every location. Design a tenant move as a managed migration with a write fence, ledger and file validation, routing cutover and reconciliation.

## 5. Country rules, language and configuration

Maintain separate settings for:

- Hosting deployment and data placement.
- Practice jurisdiction, relevant subnational rules and legal entity.
- Professional credentials and permitted activities.
- Clinic capability profile and species served.
- User interface language and owner communication language.
- Time zone, display locale, currency and document format.

For example, an English-speaking doctor at a UAE clinic can use an English interface while an owner receives an Arabic document. The clinic's policy pack is still selected from the applicable practice context. Neither a user's language nor an Arabic interface implies a country or hosting region.

Policy evaluation should accept relevant context: practice location, patient location for remote care, clinician credentials, species, medicine classification, legal entity and effective date. Treat supported policies as versioned implementations and reviewed configuration; avoid scattered `if country == ...` branches in controllers.

Use a controlled precedence model: mandatory platform safeguards, applicable jurisdiction policy, legal entity/clinic configuration, then user presentation preferences. A user preference cannot turn off a mandatory clinical or statutory requirement. Store the policy version used for material actions so past prescriptions, consent and invoices can be explained after rules change.

Country adapters should own integration details such as local fiscal submission, payment methods and certificate formats. Do not bake one country's invoice fields or medicine identifiers into every screen. Keep external submission status separate from the internal clinical event and the relevant legal document state.

## 6. Data design and lifecycle rules

Use relational tables for facts that need constraints, searching and trustworthy joins. JSONB is suitable for flexible form definitions, validated template responses and integration payload snapshots. It should not hide all prescriptions, payments and stock events inside a single unstructured patient document.

| Record | Essential meaning | Design rule |
| --- | --- | --- |
| Animal | An individual patient | Stable local identity, species and identifiers; unknown identity can follow a reconciliation workflow |
| Animal group | A herd, flock or treatment group | Preserve the relevant membership snapshot for an actual group event |
| Relationship | Ownership, care, consent authority or payment responsibility | Include scope, dates and provenance; one person can hold multiple roles |
| Encounter | A clinical episode | Own lifecycle independent of appointment, invoice and future tasks |
| Clinical note | A draft or signed professional account | Autosave drafts; record author, version and signature; use addenda after signing |
| Clinical event | An actual performed action or observation | Preserve what happened, when, to whom and by whom |
| Order | A request for work | Track acceptance, performance, cancellation and resulting work separately |
| Result review | Responsibility for interpreting a result | Track review, communication and accepted next action |
| Stock movement | A change to inventory | Link to source event, batch and location; use compensating movements |
| Invoice and payment | A charge document and a financial settlement | Separate states and allocations; a credit does not erase treatment |
| Work item | A task with an accountable owner | Explicit due time, escalation and closure criteria |

Store money as decimal values plus currency, never floating-point amounts without context. Store measurement values with units and original provenance. Capture event instants in UTC and the relevant branch time zone; recurring schedules should retain their local-time intent so daylight-saving regions behave correctly.

Use explicit concurrency versions for editable records. A stale edit should be rejected or reconciled rather than silently overwriting a second clinician's work. Separate harmless draft retries from irreversible signing or posting commands.

Avoid a universal `is_completed` flag. Clinical discharge, note signing, result review, invoice issue, payment settlement and a future recall can all legitimately have different states.

## 7. Transactions and reliable background work

### Example: recording an administered medicine

The command must distinguish intended treatment from care that has already occurred. Before treatment, enforce professional authorization and the required clinical checks. After treatment, preserve the factual record even if a price, stock mapping or external integration needs reconciliation.

Recommended command behavior:

1. Validate staff identity, tenant/branch access, animal and encounter scope.
2. Validate the requested transition, version and idempotency key.
3. Start a database transaction.
4. Persist the actual administration with its provenance and event identity.
5. Persist valid linked stock/charge entries, or durable reconciliation intents when operational mapping is unresolved.
6. Persist audit information and outbox events in the same transaction.
7. Commit; return the authoritative outcome to the user.
8. Workers process documents, messages, external synchronization and other downstream tasks.

External gateway requests should not hold this clinical database transaction open. A stock or pricing exception must be visible and assigned; it must not quietly disappear. If the database itself is unavailable, the server cannot claim to have saved the record: use the defined outage capture process and show the unsaved status clearly.

### Outbox and idempotency

The transactional outbox stores the intended downstream action alongside the committed business change. Workers claim due items, execute work, record attempts and retry with limits. The pattern addresses the failure between a database write and a separate message send; duplicate delivery still needs an idempotent consumer. [A06]

Start with a database-backed outbox if throughput permits. Add a broker when routing, independent consumers or measured load justify it. An in-memory background task queue is insufficient for work that must survive process restarts. In particular, tokio::spawn schedules work inside the current process; durable workflow state must be committed separately. Workers need bounded concurrency, claims/leases, retries, graceful shutdown and recovery after lease expiry.

Use a stable event ID and a unique effect reference. A replayed administration event must not create a second stock deduction or charge. Scope command idempotency to tenant, operation and key; retain a request fingerprint and original outcome so the same key cannot silently authorize a different action.

For incoming lab, payment or fiscal callbacks, verify the sender, persist the received message in an inbox, detect duplicates and apply a controlled state transition. Use the payment provider's idempotency and reconciliation capabilities where available. A timeout is an unknown outcome until checked, not proof that a payment failed.

Failed jobs need an operational queue with reason, attempt history, owner and a controlled replay action. Preserve causal ordering where needed, such as issuing an invoice before submitting a related credit. Do not promise universally exactly-once network delivery.

At message-send time, recheck the current contact permissions, patient status, recipient access and relevant care plan. A reminder queued yesterday may no longer be appropriate today.

## 8. Frontend architecture and ease of use

Use one staff application with role-based workspaces: reception, clinician, nurse/technician, pharmacy, billing and manager. Share navigation, patient identity, alerts and design tokens, while each role sees its own next actions. The owner portal is a separate smaller application with bookings, documents, payments and follow-up tasks.

Lazy-load major feature areas and retrieve purpose-built summaries. The doctor's consultation workspace should show the animal identity, owner/authority, important alerts, recent history, current problem, note and orders together, with further detail available progressively. It should not require loading the entire longitudinal record to open a visit.

Use typed forms for stable workflows. Reserve a metadata-driven form engine for configurable history forms and templates. A form builder should not become the only enforcement mechanism for prescriptions, signing and inventory changes; those rules belong on the server.

Support keyboard navigation, clear focus states, readable contrast and practical tablet layouts. Draft autosave must show whether data is local, saving, saved or conflicted. Make pending asynchronous work visible: queued document, awaiting lab acknowledgment, message failed, result awaiting review.

### Live notifications and reconnection

Use SSE for server-to-browser changes such as queue position, new results and task updates. Axum provides SSE responses and keep-alive support. Use WebSocket for interactions that need bidirectional messaging; Axum also exposes WebSocket upgrades. [A16] [A17]

An SSE or raw WebSocket implementation is not a drop-in SignalR server. Define a small versioned event contract, authenticated tenant/branch subscriptions, bounded per-client buffering and reconnect behavior. Use normal authorized API reads to recover current state after a disconnect. Notifications indicate that data changed; the database record is authoritative.

For multiple API instances, provide a suitable shared notification distribution mechanism. Delivery loss must be recoverable through an event cursor or a fresh state read. Apply authorization changes to active subscriptions, not only at the initial connection.

### English, Arabic and Indian languages

Use translation keys and localized formatting from the beginning. Arabic support includes right-to-left layout, bidirectional mixed text, number presentation, printed forms and human-reviewed clinical/document translations. Do not simply reverse every element; identifiers, medicine names and units can need a different direction from the surrounding sentence.

Decide deliberately whether changing language reloads a localized Angular build or uses a separately chosen runtime translation approach. Angular documents deployment of localized builds; language switching behavior should be part of the chosen implementation. [A07]

The clinical record's original content and provenance should remain available when a translated summary is shown. A translation is not a new clinical observation.

### Offline scope

Initially support a narrow, explicit field-capture workflow if required: selected assigned cases, essential downloaded data, draft observations, attachments and a visible sync queue. Protect device data and expire access appropriately. Server synchronization revalidates authorization, versions and duplicate event identities.

A generic PWA cache does not establish safe offline inpatient operation. Multi-device medication administration during an outage needs a tested site coordination process, potentially a local component or a documented paper fallback. Conflicting medication or ownership facts require reconciliation, not blind last-write-wins merging.

## 9. Security and access design

Use an established identity provider with OpenID Connect. For browser applications, prefer a same-origin Rust backend-for-frontend/session arrangement using maintained OIDC and session components: secure HttpOnly session cookies, server-managed identity tokens, CSRF validation and clear session expiry. Use a standard authorization-code flow with PKCE if a native client is introduced.

Angular's CSRF helpers only provide the client portion; the server must issue and validate the corresponding protection. Angular explicitly documents that client and server must cooperate. Route guards are useful presentation controls, while record authorization remains a server responsibility. [A08]

Combine roles with contextual permission checks: tenant membership, branch, assigned responsibilities, professional credentials and record relationships. A clinic manager may manage prices without being authorized to sign a prescription. Owners access records through their current verified relationships, not merely knowledge of an animal ID.

Private file access should be short-lived and scoped. Validate uploads and scan them where appropriate; prevent untrusted attachments from becoming executable content. Keep secrets in a secret manager and avoid credentials in tenant configuration JSON.

Separate an ordinary operational log from an audit trail recording who accessed, changed, signed or exported sensitive material. Keep patient and owner content out of routine request logs and telemetry labels. Support access should be narrowly scoped, time-limited and audited.

Retention is a policy decision with jurisdiction and record-type context. Apply it coherently to operational data, documents, exports, backups and legal holds. Do not treat a general delete button as authority to remove legally retained clinical history.

## 10. Deployment, availability and recovery

For local development, use containers for dependencies and a simple reproducible development environment. For production, a managed container platform is a practical default for the Rust API and worker, with managed PostgreSQL and private object storage. Azure Container Apps, for example, supports API endpoints, background jobs and several scaling triggers without requiring the team to operate the underlying orchestration platform. Verify service and feature availability in the chosen region. [A09]

Where availability objectives require it, use multiple API instances, a worker arrangement that tolerates restarts, and database high availability. Two API replicas on one machine do not protect against that machine failing. Configure shared session/key handling and the chosen live-notification distribution mechanism before increasing replicas.

Keep clinical APIs warm if cold-start delay conflicts with the agreed experience. Separate PDF rendering, bulk imports and expensive exports from the interactive request path. CPU-intensive or blocking work must not occupy Tokio's asynchronous executor threads. For bounded blocking tasks, Tokio provides spawn_blocking, but CPU concurrency still needs an explicit limit; a started blocking task cannot simply be aborted. Use separate worker processes and a suitable bounded CPU pool for substantial work. [A14] Place databases on private networking and use least-privilege service identities.

Deploy through CI/CD: build, tests, dependency checks, migration review, staging, production rollout and verification. Use backward-compatible expand/migrate/contract changes when API and worker versions overlap. Run schema changes through a controlled migration step; avoid every replica racing to migrate the database at startup.

Back up the database and private files, test restores, and define recovery time and recoverable data loss with pilot customers. A technically restored database is not the whole recovery: reconcile external payments, submitted fiscal documents, messages and queued effects that may have progressed after the backup point. Preserve event identities and processing history needed to prevent duplicates.

## 11. Performance and observability

Size from measured workload: concurrently active staff, owner traffic, encounter writes, uploaded images, lab imports, scheduled reminders, live connections and report jobs. Registered user count alone cannot determine RAM, CPU or database size.

Start optimization with query shape, indexes and connection management. Candidate index prefixes include `(tenant_id, animal_id, occurred_at)` for history and `(tenant_id, branch_id, starts_at)` for schedules. Select exact ordering and covering columns from actual query plans. Use bounded pagination, concise read models and explicit projections; do not materialize the whole clinical history into a large DataTable for every request.

Connection pools exist per process/data source. Increasing API and worker replicas multiplies possible database connections. Allocate a total budget below the database's tested limit and monitor wait time. Cache appropriate reference data with keys that include tenant and relevant locale/version context; invalidation follows committed changes.

Use tracing to instrument Rust requests and jobs with structured spans and events, and OpenTelemetry to correlate telemetry across API and workers. Use async-aware instrumentation; do not hold a tracing span-enter guard across an await. [A15] It is instrumentation and collection infrastructure, not the monitoring database or dashboard itself; select the backend separately. [A10]

Track product-facing reliability: consultation save failures, unresolved results, task age, duplicate callback attempts, outbox age, invoice exceptions, sync conflicts and report duration. Monitor tail latency and database waits, not only average CPU.

### Proposed pilot targets to validate

- Routine API reads and writes: agree and measure a p95 latency target under a documented representative workload.
- No cross-tenant access across API, jobs, storage, live updates, exports or AI retrieval in the isolation suite.
- Replayed commands and external callbacks produce one intended business effect.
- A failed integration leaves visible work to resolve while preserving valid committed clinical facts.
- Recovery exercises achieve the agreed recovery objectives and reconcile external effects.

These are acceptance goals, not results already demonstrated by this architecture document.

## 12. AI, reporting, video and Odoo boundaries

AI should be optional and asynchronous: draft notes, summarize permitted records, translate with review and suggest administrative work. It must not be the only way to book, chart or bill. Keep human approval for clinical content, preserve source references and make model/prompt versions traceable where relevant. Tenant-specific retrieval, processing locations and retention must follow the same access design as other data.

Keep Rust as the primary transactional backend. A specialist renderer, media system or model server can use the technology best suited to its job. This keeps the core architecture coherent while avoiding the cost of rebuilding mature specialist capabilities solely to make every dependency use Rust.

For reporting, validate the chosen renderer with actual Arabic and bilingual clinic documents: shaping, mixed text direction, embedded fonts, tables, numbers, units, signatures and print output. Run rendering through a versioned job interface with timeout and resource limits. Existing reliable report components can be integrated if they meet the requirements.

Treat video as an integrated specialist subsystem. The core product owns appointments, participants, permissions and encounter linkage; the selected media service owns media transport. Verify regional processing, recording policy and availability separately from the clinical API.

If Odoo remains in the solution, explicitly assign one system of record per domain. A practical arrangement is the veterinary application for clinical care and Odoo for agreed accounting/procurement functions. Decide exactly which system issues invoices and posts stock movements. Exchange stable source references through reliable adapters and reconcile failures; do not let both applications independently create the same ledger effect.

## 13. Repository and implementation sequence

### Repository layout

| Path | Purpose |
| --- | --- |
| `apps/staff-web` | Angular staff workspaces |
| `apps/owner-web` | Angular owner portal |
| `libs/ui` | Shared visual components and accessibility conventions |
| `libs/api-client` | Generated or maintained typed API contracts |
| `apps/api` | Rust binary: Axum HTTP hosting, browser sessions and request composition |
| `apps/worker` | Rust binary: durable job execution and integration scheduling |
| `crates/<module>` | Rust module contracts, domain, use cases and persistence; group small modules pragmatically |
| `crates/foundation` | Small shared technical foundation and validated identity types |
| `migrations` | Ordered PostgreSQL schema migrations |
| `Cargo.toml` | Rust workspace definition; frontend applications keep their own package tooling |
| `tests` | Domain, integration, isolation, workflow and recovery tests |
| `infra` | Container, infrastructure and deployment definitions |
| `docs/decisions` | Architecture decisions, ownership and operational procedures |

Start in one repository with a Rust Cargo workspace so compatible API, worker, UI and schema changes can be reviewed together. Use Rust module visibility and crate dependencies to make intended boundaries explicit. Use build-time dependency checks to prevent modules importing another module's infrastructure internals. Avoid introducing frontend microfrontends unless independent team ownership and release constraints justify them.

### Build order

| Stage | Deliverable | Exit condition |
| --- | --- | --- |
| Foundation | Identity, tenant/branch context, regional configuration, audit, migrations, files and outbox | Isolation and recovery basics work in a deployed environment |
| First clinical slice | Register owner/animal, book, arrive, consult, record care, sign, invoice and follow up | A real clinic can complete the full visit with visible exception states |
| Operational depth | Diagnostics, medicines, stock, task ownership, hospitalization as needed | Duplicate events, stale edits, result responsibility and ledger reconciliation are tested |
| India/Gulf validation | Selected country packs, Arabic/English documents, local adapters and placement rules | Launch partners validate their actual clinical, fiscal and usability workflows |
| Scale and extensions | Additional stamps, enterprise isolation, specialist modules and measured service extraction | Operational evidence justifies each additional component |

Build the first slice across modules rather than completing every master-data page before a doctor can finish a visit. Pilot it with reception, veterinary staff, pharmacy and owners, including real interruptions and mistakes. Record where work is repeated and where the next responsible person is unclear.

### High-value verification scenarios

1. A staff member cannot read another tenant's animal by changing a URL or ID.
2. A delayed background job cannot send a document to a revoked owner relationship.
3. An administration command retried after a network timeout does not duplicate treatment, stock or charges.
4. A recorded treatment remains present when pricing or an external fiscal service fails.
5. Two editors cannot silently overwrite a signed note or concurrent critical update.
6. A lab result remains assigned until review, communication and accepted next action are recorded appropriately.
7. A regional outage/recovery drill reconciles external payments and queued messages without duplicate effects.
8. An Arabic document preserves numbers, units, identifiers, signatures and reading order.
9. A field device reconnects with conflicting edits and receives an explicit reconciliation path.
10. A deployment with old and new API/worker instances handles schema and contract compatibility.

## 14. When to split services

Keep the initial core modular and transactional. Extract a module when there is evidence of independent load, different hardware needs, a distinct reliability boundary, a separate owning team or genuinely independent deployment requirements.

Likely first candidates are AI/transcription, document rendering, messaging delivery, integration adapters and analytical reporting. Each extracted service needs a clear data owner, versioned contracts, idempotency, retry behavior, observability and recovery procedures.

The architecture already supports separately scaling API and workers, adding regional stamps and giving selected tenants dedicated infrastructure. Those options should be assessed before turning tightly coupled clinical writes into distributed transactions.

## 15. Primary source register

The architecture choices are recommendations for this product. The sources below support the underlying platform behavior and patterns; they do not certify a deployment or establish every country's legal requirements.

### A01. Application deployment and internal separation

Microsoft Learn, Common web application architectures. Supports the distinction between a deployable application and its internal architecture, including horizontal scaling of monolithic applications.

[Open source](https://learn.microsoft.com/en-us/dotnet/architecture/modern-web-apps-azure/common-web-application-architectures)

### A02. Deployment stamps

Microsoft Azure Architecture Center, Deployment Stamps pattern. Supports independent repeated deployments, tenant grouping, geographical placement and dedicated deployments.

[Open source](https://learn.microsoft.com/en-us/azure/architecture/patterns/deployment-stamp)

### A03. SQLx transactions

SQLx official documentation, Transaction. Describes beginning, executing within, committing and rolling back a transaction.

[Open source](https://docs.rs/sqlx/latest/sqlx/struct.Transaction.html)

### A04. PostgreSQL row-level security

PostgreSQL official documentation, Row Security Policies. Describes policy behavior and bypass cases for owners, superusers and BYPASSRLS roles.

[Open source](https://www.postgresql.org/docs/current/ddl-rowsecurity.html)

### A05. PostgreSQL transaction-local settings

PostgreSQL official documentation, SET. Describes session and transaction-local setting lifetimes, including SET LOCAL and transaction completion.

[Open source](https://www.postgresql.org/docs/current/sql-set.html)

### A06. Transactional outbox

AWS Prescriptive Guidance, Transactional outbox pattern. Explains the dual-write problem, transactional storage of outgoing events and duplicate-processing considerations.

[Open source](https://docs.aws.amazon.com/prescriptive-guidance/latest/cloud-design-patterns/transactional-outbox.html)

### A07. Angular localized deployments

Angular official documentation, Deploy multiple locales. Describes deployment of localized application builds.

[Open source](https://angular.dev/guide/i18n/deploy)

### A08. Angular security

Angular official documentation, Security. Explains the client/server responsibilities for CSRF protection and the scope of Angular's security helpers.

[Open source](https://angular.dev/best-practices/security)

### A09. Managed container hosting

Microsoft Learn, Azure Container Apps overview. Describes API hosting, background jobs and scaling capabilities. Availability and suitable configuration require verification for the chosen region.

[Open source](https://learn.microsoft.com/en-us/azure/container-apps/overview)

### A10. OpenTelemetry

OpenTelemetry official documentation, What is OpenTelemetry? Describes instrumentation, collection and export of traces, metrics and logs, and distinguishes it from a telemetry storage backend.

[Open source](https://opentelemetry.io/docs/what-is-opentelemetry/)


### A11. Rust ownership

The Rust Programming Language, Understanding Ownership. Describes memory-safety guarantees without a garbage collector.

[Open source](https://doc.rust-lang.org/book/ch04-00-understanding-ownership.html)


### A12. Axum HTTP framework

Axum official crate documentation. Describes routing, extractors, error handling and the Tokio, Hyper and Tower integration.

[Open source](https://docs.rs/axum/latest/axum/)


### A13. SQLx query checking

SQLx official query macro documentation. Describes schema checking, build requirements and offline metadata.

[Open source](https://docs.rs/sqlx/latest/sqlx/macro.query.html)


### A14. Tokio blocking work

Tokio official spawn_blocking documentation. Describes executor blocking, CPU concurrency limits and cancellation limitations.

[Open source](https://docs.rs/tokio/latest/tokio/task/fn.spawn_blocking.html)


### A15. Rust tracing

tracing official documentation. Describes structured events, spans and asynchronous instrumentation considerations.

[Open source](https://docs.rs/tracing/latest/tracing/)


### A16. Axum server-sent events

Axum official SSE module documentation. Describes event responses and keep-alive support.

[Open source](https://docs.rs/axum/latest/axum/response/sse/)


### A17. Axum WebSocket support

Axum official WebSocketUpgrade documentation. Describes upgrading HTTP requests to WebSocket connections.

[Open source](https://docs.rs/axum/latest/axum/extract/ws/struct.WebSocketUpgrade.html)

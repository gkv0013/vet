# Veterinary Workspace

Veterinary Workspace uses Angular, Rust/Axum, Tokio, SQLx and PostgreSQL. **27 modules and 55 submodules** contain 60 registers, 10 original workflow pages, 26 master lists and 63 operational pages. This evaluation build uses fictional records.

## Clinic operations

Open **Clinic operations** and choose **Visits & admissions**, **Purchase orders** or **Settlements** according to your role. The [branch workflow guide](docs/CLINIC_RELEASE.md) covers these pages, existing cashier, accounts, care, approvals, reports and campaigns. The [booking and video guide](docs/ONLINE_ACCESS.md) covers optional self-service and relayed calls. External connections default to disabled.

Choose **Clinic operations** or visit [the local workspace](http://localhost:8080/clinic). See the [staff workflow guide](docs/CLINIC_OPERATIONS.md) for checkout, stock, bank feeds, contracts, chart forms, owner decisions and appointment requests. Branch-assigned staff use the switch above Operations desk.

## Register transactions

Open a saved record and select **Transactions** to review its operational form or confirm an internal decision. **All modules → Register tasks** lists cases waiting for review. Saving a document alone preserves the existing behavior. Today continues to handle appointments. See the [workflow map and limits](docs/REGISTER_TRANSACTIONS.md). Rebuild the local stack together through migration 0041.

## Branch and hospital workflows

Start with the [workflow guide and release limits](docs/DELIVERY_STATUS.md). This release adds branch visits, attendance, specialty reviews, stock holds, product checks, household access and direct video. It also includes local file previews, encrypted consultation drafts, bank statement import and additional test channels.

## Finance and mobile access

Open [Finance & reports](http://localhost:8080/modules?area=finance) for financial statements, ledger export, supplier payments and bank reconciliation. On a phone, open Operations desk and choose a page from Desk section. See the [accounting walkthrough](docs/ACCOUNTING.md) and [mobile audit](docs/UI_AUDIT.md). Run Start-Veterinary.cmd to upgrade the UI, API and database together through migration 0041.

## Operations, access and international evaluation

Open **Operations desk** from the sidebar, or go to [the local desk](http://localhost:8080/desk). The desk includes staff access, MFA, receivables, tariffs, commissions, stock valuation, cash close, trial balances, country reviews and exchange jobs. Each role sees its permitted sections. The desk uses the language chosen for the workspace.

### English and Arabic

Choose **العربية** at sign-in, in the top bar, in Settings or in the video room. Choose **English** to switch back. The preference is saved for this browser and origin, including on shared workstations. When browser storage is unavailable, the choice lasts until the page reloads.

Arabic switches the document to right-to-left reading order. The interface translates navigation, forms, register definitions, clinical and financial actions, status labels and common validation messages. Names, notes, clinic-defined master data, third-party content and unfamiliar server messages remain as supplied. Language changes preserve API values, clinic time zones, currencies and document settings. The language selector does not translate saved records or certify clinical or fiscal documents.

اختر **العربية** من شاشة الدخول أو الشريط العلوي أو الإعدادات أو غرفة الفيديو. للعودة اختر **English**. تبقى الأسماء والملاحظات والبيانات المسجلة بلغتها الأصلية.

Rebuild the stack together through migration 0041. Read the [setup and acceptance guide](docs/OPERATIONS_DESK.md) before enabling optional services. The default installation never submits data to providers or authorities. Continue to use fictional records.

## Phase 2 hospital workflows

Start on **Today**, check in the patient and choose **Open visit**. From the same visit you can revise a consultation, request tests, review reports, authorise a prescription and admit the animal. Open **Observations** in the inpatient record to chart measurements. For owner booking, issue a private code from the patient chart.

See the [hospital walkthrough](docs/PHASE_2.md) for the staff roles, a fictional test journey, and the limits of this evaluation.

## Verifying changes and recovering the demo

Use [the release checklist](docs/RELEASE_CHECKS.md) for automated tests, operating limits, backup setup and a recovery drill. The app remains an evaluation build. Migrations 0014 and 0015 add clinical revision history and paged workspace queries. Read [the updated API contract](docs/API_CONTRACT.md) before integrating a client.

## API and validation update

The Angular app uses [API version 2](docs/API_CONTRACT.md) and the [error code registry](docs/ERROR_CODES.md). Rebuild the API and web client together. Migration 0013 adds structured rule codes and field paths without rewriting earlier migrations or existing records. The launcher and older integrations can still use version 1. Verification commands and examples are in the API contract.

## Operations update

Run **Start-Veterinary.cmd** to rebuild the web and API containers and apply migrations through 0041. Use **admin@demo.vet** in the **demo** clinic for all modules. Existing credentials and demo data are retained. The default doctor account has a more limited menu.

- [Doctor shifts](http://localhost:8080/work/shift) → [Available slots](http://localhost:8080/work/slots) → [Token queue](http://localhost:8080/work/queue)
- [Base tariffs](http://localhost:8080/masters/tariffs) → [Price rules](http://localhost:8080/work/rate) → [Estimates and invoices](http://localhost:8080/work/invoice)
- [Commission rules](http://localhost:8080/work/rule) → [Earnings](http://localhost:8080/work/earning) → [Journal](http://localhost:8080/work/journal)

Use the [operations guide](docs/OPERATIONS.md) for setup, every new page, regional pricing and verification limits. Existing registers retain their documentation purpose. Only explicit workflow actions issue internal invoices, post selected journal entries and move stock. The optional sandbox bridge and file exchanges require explicit setup and provider acceptance. Use fictional records only.

## Set up a clinic

Open [Masters](http://localhost:8080/masters) from the sidebar. Sign in as `admin@demo.vet` in the demo clinic to add, edit, deactivate or restore entries. Other roles can browse active values. Use **History** to find the entry in the recent audit log.

For example, open **Masters → Animals & wards → Species** and select **Add species**. Under **Breeds**, select that species when adding a breed. Open animal registration and choose the species to see the matching breed suggestions. Each clinic has its own lists.

Rebuild the API and frontend together. Migration 0007 initializes existing clinics and new demo clinics with the previous species choices, General ward and Consultation. Other lists start empty. Changes leave saved records intact. See [master list coverage](docs/MODULE_COVERAGE.md#clinic-masters).

## Using the redesigned workspace

- On the **Inpatient whiteboard**, select **Needs attention**, **Overdue care** or **Results to review** to see the relevant patients across all wards. Select **Admitted patients** to clear filters. Overdue care counts tasks and results counts reports, so a filtered list can contain fewer patients than the number on a card.
- In **Reception → Registration**, use the list and grid buttons to change how you browse animals and owners. The illustration beside a patient indicates their species. Only an uploaded chart photo represents the actual patient.
- On **Today**, the calendar selects the date and each visit shows its recorded status. The ward panel links to the live census and attention queue.
- The artwork and styles load from the same web container as the app. Rebuild with the Windows launcher after updating the source.

## Find a workflow

Click a module name in the sidebar to see every page grouped by submodule. Click the arrow beside a module to explore its submodules without leaving your current page. Select a submodule to open its first page, then use the tabs to switch pages. The breadcrumb above the tabs takes you back to the module or [All modules](http://localhost:8080/modules).

- [Reception](http://localhost:8080/modules?area=reception) → Registration → Owner list
- [Clinical EMR](http://localhost:8080/modules?area=clinical) → Consultations → Vitals
- [Inpatient](http://localhost:8080/modules?area=inpatient) → Ward → Kennels
- [Billing](http://localhost:8080/modules?area=billing) → Billing desk → Invoices & credits

Press **Ctrl+K** to find a page across the clinic. Try `OPD vitals` or `IPD kennels`. A lock marks a register your role can view only. Page links stay valid when bookmarked or reloaded. Save any edits before leaving a form.

## Clinic desk update

Start Docker Desktop and double-click `Start-Veterinary.cmd` from the Veterinary folder. The launcher rebuilds the images and applies migration 0006 to the existing local database. Once ready, open [Today](http://localhost:8080/today) or reload the browser. Existing accounts still work.

- Press **Ctrl+K** or click the search bar to find a pet, owner or action. Search with a name, phone number, chip or the first eight characters of the patient number. Confirm the owner and species before selecting the chart.
- Choose **Register patient** to find an existing owner or add one. **Save & add another pet** keeps that owner selected. Each successful registration is saved separately.
- From **Today**, pick a day and book a visit or use **Walk-in** for an arrival. Select a branch and a clinician. The calendar checks overlapping bookings and published shifts.
- **Check in** issues a queue token. Choose **Open visit** as a clinical user. Verify the owner, patient, alerts and appointment time, then open the consultation, lab, medication or billing step available to your role. A veterinarian signs the encounter.
- Complete the queue token to close the appointment. **Review visit** and the patient chart reopen the saved records. Two bookings for the same animal have separate visit histories.
- A standalone consultation register entry is still available for documentation. Existing records retain their original links. Unsaved register drafts last only until reload or sign-out.
- Open a chart to see recent history, vaccination records, a patient photo and admission options. **Kennels** under Inpatient → Ward groups current stays by ward, including unassigned beds. It does not infer capacity.

The test report and screenshots from the initial release describe the earlier interface. This update adds coverage in the integration and browser suites. Test using fictional data before relying on it.

## Start the local application

Prerequisites: a running Docker Engine or Docker Desktop using Linux containers, modern Docker Compose (`docker compose`), and Python 3.10 or later. On Windows, run this command from PowerShell in this project folder. On macOS/Linux use a terminal (`python3` if needed).

```sh
python scripts/start_docker.py
```

On Windows, you can also double-click **`Start-Veterinary.cmd`**. It finds the Python launcher or Python on PATH and keeps the window open so you can read the result. From PowerShell, `./Start-Veterinary.cmd --verify` starts the app and also runs the API integration suite.

The launcher checks Docker, generates a private `.env` file only when absent, builds and starts the stack, then verifies the web entry point, sign-in and an authenticated inpatient whiteboard read. It reports success only after those checks pass. Open **http://localhost:8080** after successful startup. Read `DEMO_PASSWORD` from the local `.env` file for your demo password; credentials are not printed by the launcher. The first build downloads dependencies and compiles Rust and Angular; subsequent starts reuse the images and persistent database volume.

To also execute the API integration suite against the local demo (this adds fictional test records):

```sh
python scripts/start_docker.py --verify
```

Manual equivalent: run `python scripts/configure_demo.py`, then `docker compose up --build -d`. See [Docker launch notes](docs/DOCKER_RUN.md) for status, troubleshooting and stop/restart commands.

The composition binds its web entry point to `127.0.0.1`. PostgreSQL and the Rust API have no externally published port. The one-shot migration service holds the database administration credential; the API and worker receive only the restricted runtime credential.

This project was verified using native Rust, Angular and PostgreSQL processes. The Docker Compose configuration also passed the official Compose CLI validation. A container startup was attempted in this workspace, but Docker API access was denied; no container build or execution is claimed. The launch notes distinguish these checks from the earlier native application tests.

### Demo accounts

Choose clinic code **`demo`** for the India-configured demonstration or **`demo2`** for the separate UAE-configured demonstration. They contain independent fictional data. All seeded accounts use the password generated by the setup command.

| Email | Role | Intended evaluation |
| --- | --- | --- |
| `doctor@demo.vet` | Veterinarian, Dr Maya | Assessments, care orders, review, departure |
| `doctor2@demo.vet` | Veterinarian, Dr Omar | A second clinical user for handover/concurrency |
| `nurse@demo.vet` | Nurse, Nurse Asha | Nursing care, outcomes, handover |
| `nurse2@demo.vet` | Nurse, Tech Ravi | A second nursing user |
| `reception@demo.vet` | Reception | Owner/animal registration and admissions |
| `admin@demo.vet` | Administrator | Master list management, registers, audit and workspace review |
| `billing@demo.vet` | Billing | Finance registers |
| `inventory@demo.vet` | Inventory | Stock and purchasing registers |

Administrator access does not confer clinical authority. Use Staff access to invite users and My security to enrol an authenticator. The optional OIDC broker requires a configured provider and verified MFA. Professional credentials require separate verification.

Do not regenerate `.env` while retaining an existing database volume: changing the file does not automatically rotate database or seeded account passwords. Back up and migrate credentials deliberately. Do not use `docker compose down -v` with records you intend to keep; it removes the database volume.

## Try the main workflow

1. Sign in as a veterinarian. Open the **Inpatient whiteboard**. Its independent columns show location, clinician-assigned condition, scheduled care, diagnostic review, handover, assigned team and stage of stay. An animal with no plan or no assigned clinician remains visible.
2. Open **Owners & animals**, register an owner, and register an animal linked to that owner. Return to the whiteboard and **Admit patient**. New admissions start as **Not assessed**. A bed can remain unassigned.
3. Open the animal's record. Record a clinical assessment with its rationale; choose a location and responsible team. Assessment is independent of task completion.
4. Open **Care**. Create explicit care occurrences, including a repeated schedule. Record an actual outcome and time. Held, not performed and cancelled outcomes require an explanation; recorded facts cannot be silently overwritten. Medication and procedure scheduling requires a veterinarian; this release supplies no dosage engine.
5. Open **Diagnostics**. Record an order, collection, report, veterinarian review and communication. A received report remains distinct from a reviewed report, and the report/review history remains available.
6. Open **Handover**. Select a receiving staff member and save the note. Sign in as that recipient to accept responsibility. Sending a note alone is not acceptance.
7. Open **Discharge**. Complete preparation, resolve overdue care explicitly and assign continuing responsibility. Record actual departure separately. A veterinarian can record transfer, departure against advice or death with an explanation, retaining unresolved work.
8. Use **Continuing care** to find pending results and tasks after departure. Use **Attention queue** and **Shift summary** to review work across the ward. The summaries use recorded facts and deterministic rules; they make no diagnostic inference.
9. Open **All modules** for the rest of the platform. Each workspace has a purpose, a tailored form, descriptive states, saved records and version-aware editing. The screen states what saving a register record actually does.

## Complete module map

| Area | Included modules |
| --- | --- |
| Access and identity | Clients and authority; animal registry; animal groups/premises; appointments/resources; waitlist; previsit intake; teletriage/remote follow-up |
| Clinical care | Emergency triage; consultations/notes; problems/diagnoses; vitals/observations; care plans; consent; referrals; prevention/vaccination; palliative care/aftercare |
| Hospital care | IP census/whiteboard; timed treatment sheet; rounds/handover; discharge; surgery; anesthesia/recovery; dentistry; infection control |
| Diagnostics | Laboratory orders/specimens; result review/communication; imaging/interpretation |
| Medicines | Prescriptions/repeats; dispensing/pickup; medication administration; controlled medicines |
| Specialty care | Chronic/specialty episodes; farm health; food-chain/withdrawal tracking; equine/field care; shelters/rescue/foster; exotic/wildlife/zoo/aquatic care; reproduction/neonates; rehabilitation/behavior/nutrition |
| Stock and procurement | Product catalog/batches; purchasing/receipts/suppliers; stock movements/reconciliation; expiry/recalls/cold chain |
| Finance | Estimates/approval; invoices/credits/fiscal documents; payments/deposits/close; insurance/sponsorship; wellness plans |
| Client services | Messages/recalls/callbacks; owner portal/access cases; boarding/grooming/retail |
| Practice operations | Staffing/facilities/equipment; incidents/complaints/welfare; reporting/workload/outcomes |
| Regional services | Travel/health certification |
| Platform and governance | Practice/country configuration; users/roles/credentials; integrations/jobs/sync; documents/privacy/sharing; onboarding/audit/recovery |

The catalog has **607 tailored fields** and maps every **F01–F50** workflow in the research blueprint. Specialist sub-capabilities, such as blood products, oncology, cold-chain devices, payroll/ERP connections and wildlife permits, are explicitly mapped in the coverage document. New species, regulations and provider interfaces can extend the catalog without hiding their implementation status.

## India, Gulf and wider regional use

Country, currency, time zone, presentation direction and integration policy are separate concerns. The demo includes India/INR/Asia-Kolkata and UAE/AED/Asia-Dubai tenants. Time input uses the clinic's time zone, then stores an explicit UTC instant. Arabic terminology and local documents still require fluent clinical review before production use.

This release does not claim country certification, production fiscal submission, a universally valid vaccination schedule or medicine withdrawal interval. India GST/e-invoicing, Saudi tax/fiscal interfaces, UAE authority forms, regulated medicine processes, record retention, verified language content and hosting/processing obligations must be implemented and validated for the actual launch jurisdiction. The researched blueprint and Rust architecture describe the broader target.

## Architecture and code layout

```text
frontend/                 Angular staff workspace and unit tests
backend/src/              Rust API, domain validation, auth, worker and migrator
backend/migrations/       PostgreSQL schema, RLS, indexes and integrity rules
docs/module-catalog.json  Shared module/form schemas
docs/                     Architecture, workflow inventory and test evidence
tests/                    Real HTTP, database, browser and recovery checks
infra/                    Docker build files, Nginx and database role setup
scripts/                  Local setup, verification, backup and source packaging
```

The API is a modular application backed by one transactional PostgreSQL database per deployment. It is not split into microservices prematurely. Tenant authority comes from the authenticated session. Tenant-owned clinical tables enforce PostgreSQL row-level security with a non-superuser, non-BYPASSRLS runtime role. Views retain caller row policies. Tenant context is transaction-local.

Mutations use server-side validation and role checks. Version checks reject stale edits. Command requests carry idempotency keys, bound to the intended operation, actor and request body. Audit events and an internal outbox commit with each change. PostgreSQL notifications prompt the browser to refetch authoritative records; periodic refresh and visible stale/error states provide fallback.

The worker currently processes **internal notification bookkeeping**. It has no configured payment, WhatsApp, email, lab, fiscal, media or AI adapter. A processed internal outbox item is not evidence that an external action happened.

Sessions use opaque random tokens in HttpOnly cookies, Argon2 password hashes, CSRF protection and same-origin checks. Clinical text and account secrets are not stored in browser localStorage. The local HTTP demo explicitly sets `COOKIE_SECURE=false`; HTTPS hosting must use secure cookies and a validated identity/provisioning setup.

See [API_CONTRACT.md](docs/API_CONTRACT.md), [IMPLEMENTATION_DECISIONS.md](docs/IMPLEMENTATION_DECISIONS.md), [Global_Veterinary_App_Blueprint.md](docs/Global_Veterinary_App_Blueprint.md), and [Veterinary_App_Rust_Architecture.md](docs/Veterinary_App_Rust_Architecture.md).

## Development and verification

Native development needs Rust, Node.js 24, npm, and PostgreSQL 17. Dependencies are locked in `Cargo.lock` and `package-lock.json`. Create a restricted database role and run migrations separately; `infra/init-db.sh` demonstrates the grants. Use `MIGRATION_DATABASE_URL` for `migrate` and `DATABASE_URL` for the API/worker. The runtime URL must not be a superuser or a BYPASSRLS role.

```sh
# Backend (from backend/)
cargo fmt --check
cargo clippy --locked --all-targets -- -D warnings
cargo test --locked
cargo run --locked --bin migrate
cargo run --locked --bin api

# Frontend (from frontend/, in a separate terminal)
npm ci
npm test
npm run build
npm start
```

The development frontend uses port 4200 and proxies `/api` to port 8080. `migrate` seeds fictional demo records only when `DEMO_MODE=true` and a strong `DEMO_PASSWORD` is supplied. Runtime startup rejects an insecure cookie configuration unless demo mode is explicit.

From the project root, with the Docker demo running:

```sh
python scripts/run_api_tests.py
python -m pip install -r tests/requirements.txt
python -m playwright install chromium
python scripts/run_browser_tests.py
```

The API test suite writes uniquely prefixed fictional data; use a disposable development database. `tests/database_isolation.py` performs direct RLS/append-only tests with psql. `tests/browser_flow.py` uses Python Playwright and Chromium for real user journeys. `tests/reliability.py` and `tests/backup_restore.py` cover their named scopes. Environment/setup details and observed results are recorded in `docs/TEST_REPORT.md`.

The included GitHub Actions workflow runs Rust and Angular gates and starts an isolated Compose stack for API integration and browser checks. It has not run on a remote CI service unless the test report explicitly says so.

## Data protection and backups

To create a database backup of the local Compose deployment:

```sh
python scripts/backup.py
```

This writes a PostgreSQL custom-format dump and SHA-256 checksum under the private, excluded `backups/` folder. A backup contains sensitive data when real records are used. Restore into a separate database first and verify counts, permissions and continuity before switching an application to it. The validation report records the actual restore exercise performed for this release.

## Release boundaries

Before rollout, validate clinical usability, professional credentials, translations, regulatory workflows, ledger reconciliation, external providers and devices. Non-admin roles can be restricted to one branch on the desk. Restricted accounts cannot use the broader clinic-wide workflows. The full owner portal, external prescribing, electronic signatures, multi-region capacity, representative accessibility testing and independent recovery drills remain open.

Current list and occurrence limits are documented in the test report. This is a first executable foundation, with a broad module map and tested core flows, rather than evidence that every listed specialist operation has been implemented to production depth.

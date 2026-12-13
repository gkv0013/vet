# Veterinary Workspace — Angular client

A standalone Angular application for the Rust API in `../backend`. It uses the API's tenant session cookie and does not store authentication tokens in browser storage. Every displayed clinical record and saved action comes from `/api`.

## Run

Use Node 24 and npm 11. From this directory:

```sh
npm ci
npm start
```

The development server listens on port 4200. `proxy.conf.json` forwards `/api` to the Rust server on `127.0.0.1:8080`. Production builds use same-origin API requests; serve the generated browser directory behind the project reverse proxy, with SPA fallback for application routes.

```sh
npm run build
npm test
```

The output is `dist/veterinary-workspace/browser`. `npm run check` performs a development build with strict Angular template checking.

## Working screens

- **Inpatient whiteboard:** all returned active admissions, explicit clinical assessment, scheduled care, review responsibility, staff, ward and stay stage. Filters are visible and clearable. A truncated census is explicitly flagged.
- **Patient record:** assessment, assignment, repeated care occurrences, immutable recorded outcomes, diagnostic lifecycle and report history, recipient-specific handover, discharge preparation, actual departure and continuing-care reconciliation.
- **Owners and animals:** canonical owner registration and linked animal registration, including species, identity and known alerts.
- **Attention queue:** transparent rules based on recorded facts; it does not assign a clinical risk score.
- **Shift summary:** a printable summary built from the current census without generated clinical interpretation.
- **Continuing care:** unresolved work after departure, including exceptional departures.
- **All modules:** the backend catalog supplies all module-specific fields and document states. Core modules link to dedicated patient workflows. Other workspaces save structured records without executing regulated or external actions.
- **Activity and audit:** read-only, tenant-scoped events, with record-specific links from module detail.
- **Workspace:** clinic configuration, API availability, implementation boundaries and a right-to-left layout preview.

## Client organization

`ApiService` owns cookie-based requests, CSRF headers, error normalization and command identities. A command with an unconfirmed network/server failure retains the same idempotency key for a retry of the same payload during the current session. This does not implement an offline write queue.

`ClinicalStore` refreshes the authoritative census after SSE change notifications and every 30 seconds. A server-time offset drives due-state calculations. Old data remains clearly marked when refresh fails, and all patient state is cleared on a session change. Patient forms use the version returned by the API so the server can reject concurrent edits.

Clinical conditions and task timeliness are separate concepts. Completing care never sets a patient's condition to stable. Unassessed patients, empty plans and unassigned staff remain visible.

The dedicated clinical components live in `src/app/clinical`. Module forms are built from the installed catalog, with schema-based required fields and types. Server-side validation and permissions remain authoritative.

## Regional behavior

Clinical dates are entered in the tenant's IANA time zone and sent as UTC instants. The Temporal polyfill rejects nonexistent and ambiguous daylight-saving local times. This covers India and Gulf offsets without relying on the operator's device time zone.

The current interface is English. Unicode and Arabic record content are supported; the workspace page can preview right-to-left layout. This preview is not a verified Arabic clinical translation or a claim of regulatory compliance.

## Verification

The frontend unit suite covers clinical-condition independence, repeated care outcomes, explicit attention gaps, diagnostic responsibility, India/Gulf time conversion, daylight-saving ambiguity, CSRF/cookie requests, retry idempotency, expired sessions and unconfirmed logout. The project-level browser and API tests exercise real persistence separately.

Do not interpret the module catalog as a finished integration with external laboratories, payment providers, tax systems, stock ledgers, insurers or government services. Those workflows require separately implemented and validated capabilities.

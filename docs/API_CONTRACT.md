# Veterinary Workspace API contract

## Branch workflows through 0041

Use `POST /api/expansion/{area}/query` for lists and `POST /api/expansion/{area}/command` for writes. Supported areas are [checkout](CHECKOUT_V2.md), [finance](FINANCE_V2.md), [clinical](CLINICAL_V2.md), [office](CLINIC_RELEASE.md), [ward](BRANCH_CARE.md), [supply](PURCHASE_ORDERS.md) and [settlements](SETTLEMENTS.md). Both endpoints require a session, CSRF header, branch UUID and action. Actor and tenant are session-derived. Queries accept optional `q` and an integer `offset` from 0 to 1,000,000. The result has up to 50 `items` and a `more` flag. Writes require a UUID `Idempotency-Key`. A changed payload or actor cannot reuse a key.

Office queries include `run`, `reports`, `overview`, `rules`, `reviews`, `staff`, `leads`, `visits`, `audience` and `campaigns`. Commands include `saveReport`, `rule`, `vote`, `advance`, `portal`, `revokePortal`, `permission` and `campaign`. The portal code appears only in the first successful response. Reissue if lost. Use the existing public page and owner booking endpoints with that code. See [private adapters](CLINIC_RELEASE.md#private-service-adapters) for separate deployment credentials.

- `POST /api/clinic/public` accepts `page`, `slots`, `reserve` and `confirmBooking` for [verified booking](ONLINE_ACCESS.md). A portal invoice may carry a temporary `paymentUrl`. The owner's browser cannot confirm capture.
- `POST /api/work/encounter` accepts positive `visitVersion` and `patientVersion` together on a new visit-linked note. A stale or mismatched visit returns 409 before creating an encounter. See [offline review](OFFLINE_DRAFTS.md).
- `POST /api/rooms` accepts `{"action":"ice","id":"<video UUID>"}` for the assigned veterinarian. Guest `offer` on `/api/owner-call` includes `ice` after invitation validation.
- Private JSON callbacks include [diagnostics](DIAGNOSTICS.md), [outbound dispatch](OUTBOUND.md), [settlement instructions](SETTLEMENTS.md) and [hosted terminal links](HOSTED_CHECKOUT.md). Service scope comes from the deployment. Never proxy these endpoints to the public web.

## Clinic operations

Migrations 0026–0029 add three JSON endpoints. Use the [staff guide](CLINIC_OPERATIONS.md) for workflow prerequisites and CSV formats. Send X-API-Version 2 for the standard response envelope. Tenant and user come from the session. Branch restrictions apply to both authenticated endpoints.

| Endpoint | Request and response |
| --- | --- |
| POST /api/clinic/query | Session and CSRF. Supply branch UUID, action, optional q and offset. Returns items and more with up to 50 rows. Patient-specific queries require patient. Reports require from and to as ISO dates. |
| POST /api/clinic/command | Session, CSRF and UUID Idempotency-Key. Supply branch, action and the action-specific fields. New writes return an id. A replay returns the same receipt without bearer codes. |
| POST /api/clinic/public | Origin checks and an opaque tenant-qualified code. A page request returns public information or a single decision prompt. A request carries a client-generated UUID key and contact permission. A decide request carries the typed signer, confirmation and decision. |

Preview a checkout with action `preview`, patient, provider, sources from the charges query and an optional cart of lot and qty objects. The preview is rolled back. Issue using action `checkout` with the same selection, the returned signature, settlement method and reference. The server recomputes the quote, rejects changed inputs and issues, allocates and optionally records settlement in one transaction. A pricing signature is a change detector. The authenticated role and access checks authorize the operation.

Public page and decision links use URL fragments. Store only the digest. Replacing a publication revokes the old link. A typed consent response must still be reviewed with the consent register command.

## Register commands

Migration 0025 adds the following authenticated routes. See [the action map](REGISTER_TRANSACTIONS.md) for supported reference formats. Appointments continue through their existing routes.

| Route | Contract |
| --- | --- |
| GET /api/modules/{moduleId}/records/{id}/transactions | Returns document version, transaction step, role-filtered actions, optional linked work with current state, and newest-first immutable decision history. |
| POST /api/modules/{moduleId}/records/{id}/transactions | Requires version, step, action, CSRF and UUID Idempotency-Key. Use exactly one of the two command shapes below. Returns id, label, state and, for the first successful invitation or share only, a private code. |
| GET /api/register-tasks | Accepts page, size and q. Returns pending cases with an available next decision for the caller. Assignments sort first, followed by due time. Only the named witness sees a witness task. |

Use the action value returned by GET. For a work action supply the existing create payload in command, including fields and optional visitId. Use the ordinary work route for subsequent moves. For internal actions supply a trimmed note of 2–600 characters, taskKind for schedule, or branch, day and opening for cashClose. Cash close accepts notes up to 300 characters. Examples follow.

```json
{"version":1,"step":0,"action":"owner","note":"Identity and contact verified"}
```

```json
{"version":2,"step":0,"action":"payment","command":{"fields":{"ref":"b499e1a3-ccca-4a7c-a2fb-801982f34bd8","name":"Demo receipt 17","method":"Cash","amount":"15.00"}}}
```

The server locks the source and checks the current version and step. A new key cannot repeat a completed step. A stale version, mismatched context or invalid transition rolls back all effects. Reuse the same key and body after an uncertain response. Receipts omit private codes. A linked list row adds transaction with state, source version, assignment and due time. A later document edit does not repost work or amend its transaction history.

## Branch operations and staff access

Migration 0018 adds the following endpoints. Use the existing version 2 envelope. The authenticated access and desk commands require a UUID Idempotency-Key and session CSRF token. Use a new key for a changed intent. Auth endpoints have their own single-use codes. Keep them out of logs, URLs and persistent client storage.

| Route | Contract |
| --- | --- |
| GET /api/auth/methods | Returns the SSO enabled flag. |
| POST /api/auth/activate | One-time staff invitation `code` and new `password` of 12–128 characters. Then sign in normally. |
| POST /api/auth/factor | With CSRF, `begin` requires the current password. Confirm the returned key within ten minutes using `action=confirm` and a six-digit string `otp`. Confirm returns eight single-use recoveryCodes once. A 32-character recovery code may replace otp on login. Starting replacement of an active factor also requires otp or a different unused recovery code. Other sessions are revoked on confirmation. |
| GET /api/access | Admin only. Request page, size and q for a staff page with versions and active session counts. |
| POST /api/access | Admin uses `action=invite` with name, email, role and optional branch ID or OIDC subject. Other actions use id and version. Invitation codes are returned once and excluded from replay. |
| GET /api/desk | Requires section. Optional branch, from, through, q, page and size. Size defaults to 25, maximum 100. Dates use the branch time zone and include both endpoints. Default 30 days, maximum 366. Returns items, more, page, size, revision, branch context, optional profile and summary. |
| POST /api/desk | Requires branch, action and current id/version except for profile and close. Submit money as decimal strings. See [action details](OPERATIONS_DESK.md). |
| GET /api/operations | Administrator request, connection and internal queue counters. |

Internal endpoints are blocked by the web proxy. API services expose `/api/internal/metrics` to the private monitoring network. The sandbox worker and identity service each use independent bearer secrets for `/api/internal/exchange` and `/api/auth/federated`. Never publish the API port directly.

## Branch and patient extensions

* `GET /api/work?index=true&section=invoice&page=0` requests 50 rows with `more`, `states`, `revision` and selected labels. Optional `q`, `site` (branch UUID) and `status` apply on the server. Index mode excludes stock, slot and journal projections. Omit these filters for the 200-row reference pages.
* `GET /api/desk` also accepts `visits`, `contacts`, `rounds`, `team`, `timebook`, `materials`, `stockLog`, `remittance`, `settlements`, `products` and `pairs`. The [workflow guide](DELIVERY_STATUS.md) lists the corresponding commands and role limits. Use the current item ID and version, a note and the action-specific fields. Financial posting commands still require branch currency.
* `POST /api/animals/{id}/booking-access` accepts `family` with `branch` and `consent` or `revokeFamily` with `branch`. Return the household code once. A new grant replaces the old one for that owner and branch. `POST /api/owner-summary` with `code` returns household pets, upcoming times and recent owner balances or a published individual summary, according to the grant.
* `POST /api/rooms` requires an authenticated assigned veterinarian and CSRF. `create` takes the video entry ID and SDP, returns a room ID and a five-minute code. `poll` and `close` take the room ID. `POST /api/owner-call` accepts `offer` with the code or `answer` with code and SDP. A reply consumes the code. Signalling is ephemeral and does not provide idempotent command replay. Use a new invitation after a failed handshake. Exclude codes and SDP from logging.
* The private exchange worker can take `email` and `sms` jobs in addition to `whatsapp` and `payment`. Validation does not mark a clinic message delivered. The browser converts supported HL7 test files to the existing FHIR import contract.

## Hospital workflows

Rebuild the API, worker and web client together through migration 0029. Use the version 2 envelope described below. Authenticated writes require the session CSRF token and a fresh UUID Idempotency-Key for each new command. Retry the same command with the original key.

| Endpoint | Request and response |
| --- | --- |
| `POST /api/animals/{id}/booking-access` | Staff send `action=issue` and an optional branch UUID for a new booking, or a future appointment's `visitId` and integer `version` to manage it. The original response includes `code` and `expires`. A retry omits the code. Use `action=revoke` to remove access, or `action=remind` with visitId, version, channel and consent reference for a queued reminder. Channels are Phone, Email, SMS and WhatsApp. |
| `POST /api/owner-booking` | Public capability endpoint. Send the private code in the JSON body only. `action=slots` and optional clinic date `day` return the site, patient name, zone, current start, date range and slots. For `action=book` echo the slot's exact `shift` and `starts` along with day. Use `action=cancel` for a management code. One successful mutation consumes the code. An identical retry can retrieve its receipt within the expiry period. |
| `POST /api/work/{kind}` | New encounter fields include body (subjective), objective, assessment and plan. Prescription accepts route, frequency and through. Result accepts externalId and flag (Routine, Urgent or Critical). Existing field definitions are returned by the workspace. |
| `GET /api/work/{id}/history?page=0` | Role-filtered history includes version, event, reason, requestId and clinical note snapshot where recorded. Pre-upgrade entries may have null metadata. |
| `GET /api/work/{id}/supply?page=0` | For an authorised or partially supplied prescription, read the order summary with remaining quantity and available branch lots by expiry. Use explicit paging to receive the order summary. Final validation and stock posting occur when dispensing. |
| `POST /api/admissions` | Optional visitId must identify a checked-in appointment for the selected animal. Only one admission can use that visit. Detail exposes visitId and continuing care can include pendingVisit. |
| `GET /api/admissions/{id}/observations?page=0` | Paginated measurements, newest first, with actor, server time and recorded values. Admin, vet and nurse have read access. |
| `POST /api/admissions/{id}/observations` | Nurse or vet sends current admission version, at least one numeric weightKg, temperatureC, pulse or respirations and optional note. Pulse and respirations are positive integers. Returns the entry ID. Reload the admission for the new version. |

Workflow transitions use id, version and move. The new moves also take a required reason of up to 1,000 characters. Encounter `revise` includes a note object with required body and optional objective, assessment and plan. A signed encounter accepts a vet `addendum`. Lab `recollect` returns a collected or processing sample to ordered. Result `communicated` records the contact after signature. Prescription `stopped` closes the remaining balance. For the existing `authorised` move on a prescription with patient alerts, send `checked=true` after reviewing the alerts.

## Paged reads and signed records

- `GET /api/owners`, `/animals`, `/modules/{moduleId}/records`, `/audit`, `/follow-ups` and `/modules/{moduleId}/records/{id}/revisions` accept zero-based `page` and `size` from 1 to 500. Specify either for `{items,page,size,more,revision}`. Explicit pages default to 50. Omitting all filters preserves legacy arrays with their original bounds. Directory search retains its own 24-row contract.
- Owner, animal, register, audit and master lists support literal `q` searches up to 200 characters before paging. Master pages return `items,total,all,active,more,revision` and accept `status=all|active|inactive`. Inactive entries are visible to administrators only. Never log search terms or include clinical text in monitoring labels.
- Whiteboard, patient timeline and day schedule accept the same page and size inputs. Retain their original collection keys and use `more` for continuation. Default first responses contain up to 500, 200 and 500 items respectively. Use the same size for all pages. Compare the revision on each read. If it changes, begin a fresh traversal. Revision is a change indicator, not a durable snapshot token. Only an unchanged dataset guarantees stable offset traversal.
- `GET /api/work?section={kind}&page=0` returns up to 200 items per collection. Page zero contains form definitions and requested day slots. Fetch additional chunks while `more` is true. Only the selected workspace gets full detail, with role-based redaction. Read selected entry history via `GET /api/work/{id}/history?page=0`. Unpaged workspace clients retain the legacy response.
- Register read permissions apply to lists, details and timeline summaries. Clinical groups permit administrator, veterinarian and nurse. Finance permits administrator, billing and veterinarian. Stock permits administrator, inventory and veterinarian. Governance permits administrator. Other catalog groups retain authenticated clinic access. Write rules remain separate.
- After a consultation is signed, use amended or closed for changes. Authorized prescriptions and signed certificates retain their later lifecycle states. A veterinarian must provide `amendmentReason` of 1–500 characters on each subsequent update. The patient cannot change. Every signed version stores its own title, status, data, reason, time, signer and request reference. Pre-upgrade signatures retain their known values without an inferred signer. The revision endpoint permits clinical staff and administrators.
- New audit entries have `actorId` and `requestId` in addition to the display name. Older entries can have null identifiers. Audit feed and search hide assessment and departure notes. Authorized veterinarians and administrators can request the original through `GET /api/audit/{id}/detail` when `hasDetail` is true. `/api/ready` returns HTTP 503 if a database read cannot complete within two seconds. The administrator operations endpoint reports pool size, idle connections and oldest pending outbox age in seconds.


## Version 2

The Angular client sends `X-API-Version: 2` to every JSON endpoint under `/api/`. Requests keep their resource-specific bodies. Send `Content-Type: application/json` when there is a JSON body. Use the session cookie and CSRF token as described below. Continue to send the same idempotency key for a retry of an unconfirmed command. A request ID identifies a single HTTP attempt and is never an idempotency key.

All JSON successes have `success`, `code`, `message`, `data` and `requestId`. Endpoint descriptions below describe the content of `data`. Lists stay lists, paged results retain `items` and `more`. A 204 logout, a HEAD response and an active server-sent event stream have no JSON wrapper. `X-Request-ID` on the response matches the body ID. Treat it as an opaque reference. The API generates a new UUID per attempt. Nginx supplies its own ID on local gateway errors.

```json
{"success":true,"code":"APPT_CREATED","message":"Appointment booked successfully.","data":{"id":"5f97ea35-943e-4839-9a6d-dcd449a5812a","status":"confirmed","version":1},"requestId":"a93fc2af-f62c-45aa-8f92-1accff83de39"}
```

Failures use the HTTP error status with `success: false`, a stable code, display message, `errors` and `requestId`. The validator reports the first actionable issue. `errors` is empty for a failure unrelated to a field. Bind fields by path, and use the machine code to choose recovery. Do not parse the display text. The following booking example has HTTP status 409.

```json
{"success":false,"code":"APPT_SLOT_UNAVAILABLE","message":"The patient, doctor, site or room is unavailable for this time.","errors":[{"field":"data.starts_at","code":"APPT_SLOT_UNAVAILABLE","message":"The patient, doctor, site or room is unavailable for this time."}],"requestId":"76d879df-fa0c-4015-a7c4-a23ca9cf5a34"}
```

| HTTP | Meaning | Expected client action |
| --- | --- | --- |
| 400 or 422 | Invalid request, format or field | Keep the draft and correct the identified input. |
| 401 | Sign-in or session problem | Sign in again when the session has expired. |
| 403 | CSRF, origin or permission failure | Verify the session and allowed action. |
| 404 or 405 | Unavailable resource or method | Verify the resource and route. |
| 409 | Business rule or concurrent edit | Use the code to resolve the specific conflict. A stale record needs a refresh. A busy slot needs another time. |
| 413 or 415 | Body too large or unsupported media type | Reduce the body or send JSON. |
| 429 | Sign-in rate limit | Wait before trying again. |
| 500, 502, 503 or 504 | Service failure or uncertain result | Retain the reference, check saved state and reuse the same command key for a retry. |

The [error code registry](ERROR_CODES.md) groups codes by cause. Rejections raised by clinic rules keep the original PostgreSQL state. The API reads the structured rule identifier and field from the database diagnostics. Internal database details stay on the server.

Transport metadata uses camelCase. Schema keys inside `data`, `fields` and `detail` retain the names in their catalog. This includes `patient_id` and `starts_at`. For the workflow projection, use `visitId` and `sourceId` in v2. UUIDs are strings. Timestamps use ISO 8601 with a UTC offset. Clinic-local dates use the tenant time zone.

## Compatibility

Omitting the version header or sending `X-API-Version: 1` selects the original response shapes for older clients, the launcher and scripts. Legacy JSON errors use `{"error":{"code":"...","message":"..."}}`. Version 1 retains `visit_id` and `source_id` on operational rows. Both versions enforce the same permissions, validation and transaction rules. Unsupported versions return HTTP 400 and `UNSUPPORTED_VERSION`. Deploy the database and API together before loading the new frontend.

## Visit identity

- On creation, `POST /api/work/{kind}` accepts an optional top-level `visitId` UUID with `fields` for encounter, lab, imaging, prescription, treatment, invoice, surgery, prevention, message and share. It must reference an arrived or completed appointment in the same tenant for the same patient and branch. New encounters require an arrived appointment. A visit accepts one non-cancelled encounter. Transitions cannot change the link.
- `GET /api/work` returns nullable `visitId` on entries. Children linked by a source record inherit the visit. Queue entries also carry the original appointment ID in `detail.visit`. No date-based matching is performed.
- `GET /api/animals/{id}/chart` includes role-visible operational summaries with `workId` and optional `visitId`. Open the original record for clinical text. Existing register events retain `record`.
- A token completion or cancellation updates its arrived appointment in the same transaction. Once checked in, patient, branch and clinician are fixed. Active linked work prevents cancellation. A completed appointment is read-only.
- Signing encounters, signing or rejecting results, authorizing prescriptions, advancing surgical care, confirming aftercare and reviewing or issuing travel records require the vet role. Register create and update enforce vet-only attestation for consultations (signed, amended), prescriptions (authorized) and travel certificates (signed, issued). The update check includes the previous state.
- Ownership transfer revokes published shares and cancels queued or failed messages for the patient. Confirming aftercare cancels queued or failed messages for the patient. Previously delivered messages cannot be recalled.

## Branch operations

| Route | Behaviour |
| --- | --- |
| `GET /api/branches` | List additional sites in the authenticated clinic. The tenant ID identifies the main site. |
| `GET /api/work?day=YYYY-MM-DD` | Return role-filtered forms, rows, history, active master choices, stock, journal and open time slots. The optional date uses the clinic time zone. The server supplies the allowed initial fields and state changes. |
| `POST /api/work/{kind}` | Create with `{"fields":{...}}` or transition with `{"id":"uuid","version":1,"move":"issued"}`. Send a session, CSRF and UUID Idempotency-Key for either action. Returns id, label and state. |
| `POST /api/owner-summary` | Supply `{"code":"<clinic UUID>.<secret>"}` in the request body. An unexpired, unrevoked secret returns only title, summary and expiry. Invalid codes return 404. |

Payment and price inputs accept decimal strings. Quote lines carry a tariff UUID and a positive integer qty. Existing appointments use the original register endpoint. The API validates patient, branch, vet, overlap and published shifts at save time. Arrivals can generate a queue token. Clinic-scoped command receipts, ledger changes and audit events commit in the same transaction. The temporary share code is returned once and excluded from request receipts and history.

The [operations guide](OPERATIONS.md) describes actions and external dependencies. Operational document keys follow the form schema. Journal rows use sourceId in v2. Date/time form values need a UTC offset. Rows have integer versions. Validation errors return 400, disallowed actions 403 and conflicting versions or bookings 409.

## Clinic masters

The authenticated clinic scopes every list. Valid `kind` values are `departments`, `specialties`, `locations`, `designations`, `species`, `breeds`, `wards`, `kennels`, `complaints`, `diagnoses`, `vitals`, `procedures`, `vaccines`, `services`, `tests`, `specimens`, `laboratories`, `products`, `medicines`, `units`, `suppliers`, `manufacturers`, `tariffs`, `taxes`, `discounts` and `payers`.

| Route | Contract |
| --- | --- |
| `GET /api/masters/{kind}` | Return entries sorted by name. Administrators receive all entries and other roles receive active entries. |
| `POST /api/masters/{kind}` | Administrator. Send CSRF and a UUID Idempotency-Key. Return the created entry. |
| `PUT /api/masters/{kind}/{id}` | Administrator. Send CSRF, the editable fields and current integer `version`. Return the updated entry. |

The body requires `code`, `name` and boolean `active`. Optional `notes` can contain up to 500 characters. Codes are normalized to uppercase and must match `[A-Z0-9][A-Z0-9_.-]{0,31}`. Names are trimmed and limited to 80 characters. Each entry adds `id`, `version`, `updatedAt` and nullable `parentName` to the editable fields.

Send a `parentId` UUID for breeds (species), specialties (departments), kennels (wards) and tariffs (services). Send numeric `amount` for tariffs (nonnegative and below 10 billion, using clinic currency precision), taxes and discounts (0 to 100 percent, up to two decimal places). Omit inapplicable fields or send null.

An unknown list or out-of-scope target returns 404. A stale version, duplicate code, duplicate case-insensitive name within a parent, disabling the last active species or disabling a parent with active children returns 409. Invalid input and invalid parents return 400. Each write records an audit and outbox event in the same transaction. Use `active: false` to retire entries. No hard delete is exposed.

## Directory and schedule

Every request uses the authenticated clinic. The API obtains the time zone and clinic from the session.

- `POST /api/directory/search` accepts optional `q`, zero-based `page`, `owners`, `ownerId` and `animalId`. The response contains up to 24 `items` and `more`. Send the CSRF header. This read takes no command key. Each owner includes a pet count. Patient results include the owner phone and current admission, ward and bed when present.
- `GET /api/animals/{id}/chart` returns `patient`, up to 200 recent `events` and `more`. The chart includes the portrait. Module events are linked by patient ID and sorted by update time.
- `PUT /api/animals/{id}/portrait` takes `version` and `image`, either a JPEG data URL with at most 48,000 base64 characters or explicit null to remove. Omitting image, misspelling a key or passing an invalid type rejects the request before any write. Registration roles may write. The server checks version, records an audit event without image bytes and returns the new version.
- `GET /api/schedule/{YYYY-MM-DD}` returns up to 500 appointment records in clinic-local day order as `items` with `more`. Linked rows include patient name, owner name and species. Create and update appointments through the existing versioned module routes.
- `GET /api/modules/{module_id}/records/{id}` opens a single linked record even when it falls outside the register list.

## Authentication

- `POST /api/auth/login` body `{tenantCode,email,password,otp?}` -> `{user,tenant,csrfToken}` and HttpOnly session cookie. Passwords are Argon2 hashes, sessions are server-side. Login is rate limited. Login credentials are development seed data only when DEMO_MODE=true.
- `GET /api/auth/me` -> same shape, or 401.
- `POST /api/auth/logout` with X-CSRF-Token -> 204.
- `user`: `{id,name,email,role}`; role admin|vet|nurse|reception|billing|inventory.
- `tenant`: `{id,name,code,country,currency,timeZone}`.
- Send X-CSRF-Token for every authenticated mutation and Idempotency-Key (UUID) for command POSTs. Browser cookies use same origin. Do not expose session tokens in JSON or localStorage.

## Canonical domain responses

- owner: `{id,name,phone,email,notes,version}`
- animal: `{id,ownerId,name,species,breed,sex,birthDate,weightKg,microchip,alerts,version,ownerName}`. Optional fields are null or blank. Birth dates are calendar dates and cannot exceed today in the authenticated clinic's time zone.
- admission: `{id,animalId,animalName,species,ownerName,ward,bed,condition,conditionAssessedAt,conditionAssessedBy,reason,attending,nurse,stage,admittedAt,dischargedAt,version,alerts,tasks,results,handover,discharge}`.
- condition: `not_assessed|stable|monitoring|priority_review` (clinician assigned).
- stage: `admitted|active_care|procedure|recovery|discharge_preparation|discharged`.
- task: `{id,admissionId,name,kind,dueAt,status,actualAt,recordedAt,performedBy,note,version}`. kind `observation|medication|feeding|procedure|communication|other`. status `scheduled|completed|held|not_performed|cancelled`. Timeliness is derived independently from dueAt and serverTime. Medication rows are care-order records, not an autonomous dose/prescribing engine.
- result: `{id,admissionId,name,status,summary,reviewedBy,reviewedAt,version,history}`. status `ordered|collected|resulted|reviewed|communicated`. History entries preserve `{fromStatus,toStatus,summary,actor,actorId,at}`; original report content remains available after review/communication.
- handover: `{note,fromStaff,toStaff,toStaffId,acceptedAt,acceptedBy,version}` or null. Acceptance is authorized by stable `toStaffId`, not the display name.
- discharge: `{medicalApproved,instructionsReady,medicinesReady,followUpAssigned,ownerInformed}`.

## Core routes

- `GET /api/health` -> `{status,version}` (no secret diagnostics).
- `GET /api/staff` -> `{id,name,email,role}[]` for active staff in the current tenant. Assignments must resolve to eligible staff; display names are used by this first release.
- `GET /api/whiteboard` -> `{patients: admission[],serverTime,revision}`. Covers active admissions across pages even with no tasks, care plan, or assigned clinician.
- `GET /api/owners`; `POST /api/owners` body `{name,phone,email,notes}`.
- `GET /api/animals`; `POST /api/animals` body `{ownerId,name,species,breed,sex,birthDate,weightKg,microchip,alerts}`.
- `POST /api/admissions` body `{animalId,ward,bed,reason,attending,nurse}` -> admission. condition defaults to not_assessed. Prevent duplicate active animal admission and occupied ward/bed in one tenant. Unknown bed is allowed as an explicit blank pending assignment.
- `GET /api/admissions/{id}` -> admission (including discharged).
- `PATCH /api/admissions/{id}` body `{version,ward,bed,attending,nurse,stage}`. Do not allow discharge through this endpoint.
- `POST /api/admissions/{id}/condition` body `{version,condition,note}` -> admission. Only vet can record an assessed condition; admin is not automatically a clinician.
- `POST /api/admissions/{id}/tasks` body `{name,kind,dueAt,repeatCount,intervalMinutes}` -> task[]. repeatCount 1..48, intervalMinutes >0 when repeats; tasks reflect explicit user orders. Medication order creation requires vet.
- `POST /api/tasks/{id}/outcome` body `{version,status,actualAt,note}` -> task. Completed/held/not_performed/cancelled require appropriate role; exceptions need note; future actualAt rejected. Existing factual outcomes are not silently overwritten. Repeating the same idempotency key returns the same outcome. Does not change clinical condition.
- `POST /api/admissions/{id}/results` body `{name}` -> result.
- `POST /api/results/{id}/transition` body `{version,status,summary}` -> result. Enforce ordered→collected→resulted→reviewed→communicated (direct ordered→resulted allowed for imported/manual reports). Review requires vet.
- `PUT /api/admissions/{id}/handover` body `{version,note,toStaff}` -> handover. New handover version 0; edit with observed version. Mark acceptance separately.
- `POST /api/admissions/{id}/handover/accept` body `{version}` -> handover. Record current user.
- `PUT /api/admissions/{id}/discharge-checklist` body `{version,medicalApproved,instructionsReady,medicinesReady,followUpAssigned,ownerInformed}` -> admission. Only vet can change medicalApproved. Administrative checklist updates never imply actual departure.
- `POST /api/admissions/{id}/discharge` body `{version,note,disposition?}` -> admission. Disposition is routine (default), transfer, against_advice or deceased. Routine departure requires the checklist, no unresolved overdue scheduled care (resolve explicitly), and responsibility assigned for pending results. Exceptional departures require a veterinarian and a reason; they record actual departure while preserving unresolved work. An unassigned exceptional case with pending diagnostics is assigned to the acting veterinarian. No care occurrence or result is automatically completed. Admission responses include nullable `disposition` and `departureNote`.
- Post-departure outcomes may reconcile inpatient tasks only with an actual time no later than departure. Communication/other tasks can be completed later as follow-up. Exceptions still require reasons, and cancellation remains veterinarian-only.
- `GET /api/follow-ups` -> admissions with unresolved results or scheduled follow-up work after discharge.
- `GET /api/audit` -> `{id,at,actor,action,entityType,entityId,summary}[]`. Read-only to authorized staff; tenant scoped.
- `GET /api/operations` -> an authorized, tenant-scoped internal outbox summary. Processing here records internal bookkeeping only; it is not proof of external delivery.
- `GET /api/events` -> SSE event `changed` with `{revision}`. Notify only after commit. Client refetches authoritative data on reconnect. Session must be valid.

## Broad module coverage

- `GET /api/modules` returns only the catalog definitions readable by this role. Administrators see the complete catalog.
- `GET /api/modules/{moduleId}/records` -> `{id,moduleId,title,status,data,version,createdAt,updatedAt}[]`.
- `POST /api/modules/{moduleId}/records` body `{title,status,data}` -> record.
- `PUT /api/modules/{moduleId}/records/{id}` body `{version,title,status,data,amendmentReason?}` -> record.
- Validate allowed module IDs, states, field names/types/required fields from the catalog on the server. Audit every change. Generic records are registry/workflow documentation only: they must never authorize prescriptions, claim medicine administration, settle payments, issue a fiscal invoice, sign certificates, change stock ledgers, or write audit entries.
- The UI must state that specialized external integrations are not connected. Show specific record forms for each module, meaningful detail and history, and explicit workflow stages. No dead placeholder buttons.

## Frontend screens

Login; clinical overview; inpatient whiteboard; patient detail with care/results/handover/discharge tabs; owner/animal registry; admissions form; attention queue; shift summary; module explorer with grouped navigation and schema-based forms; read-only audit; regional preferences/info. Responsive desktop/tablet/mobile. English interface with Arabic direction support where feasible, never claim complete verified clinical translation.

## Cross-cutting requirements

Server-enforced tenant and role scope; PostgreSQL transactions and RLS defense; no trusting tenant IDs from request bodies; optimistic version checks; bounded pagination/list limits; parameterized SQL; no fake save; clear network/error/loading/stale states; no automatic critical/stable classification; no patient disappears because of missing plans; visible active filters; no external real emails/payments/clinical data during development.

## Verification

From the backend directory, run `cargo test --locked`. From the frontend directory, run `npm test`. With a disposable PostgreSQL database, run `psql -X -v ON_ERROR_STOP=1 -f tests/operations_runner.sql` from the repository root using a role able to create the isolated test role. The SQL runner rolls back its transaction. The integration suite in `tests/api_integration.py` exercises v1 and v2 against the demo stack, including explicit photo removal and rejected updates. Use fictional records only.

## Accounting in the operations desk

Use authenticated GET /api/desk with branch, section, from, through, q, page and size. The accounting sections are accounts, ledger, payables, bank, unmatched and bankHistory. Each returns items, more, a revision and a branch summary. Amounts are decimal strings. The ledger row ID identifies the journal leg. Its source UUID identifies the posting for reversal. An unmatched row ID identifies a bank source. Read [the accounting guide](ACCOUNTING.md) for report cutoffs and restrictions.

All commands below use POST /api/desk with the session, CSRF header, UUID Idempotency-Key, action, branch UUID, currency and note. Clients must preserve the key after an uncertain response. Server time, actor, role and clinic come from the session and database. Billing and administrators can read the six sections and record bank matches and supplier payments. Adjustments, reversals and bank sign-off require administrator access.

| Action | Additional request fields |
| --- | --- |
| adjust | reference, debit, credit, amount |
| paySupplier | order id, version, reference, amount |
| reverse | source id, version, reference |
| offset / undoOffset | reversal source id, version. Administrator only. |
| importBank | lines array of 1–200 objects containing day, reference, amount |
| match | statement id, version, sources array of 1–50 bank source UUIDs |
| unmatch / voidLine | statement id, version |
| closeBank | day and signed closing amount |

For each target use the key id. Success contains id and state, with count on import. No endpoint sends a payment. Conflicting allocations, reuse and out-of-date versions return HTTP 409. Input errors return 400 and unauthorized roles return 403.

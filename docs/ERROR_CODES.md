# API error code registry

The code identifies a condition independent of the display language. The HTTP status is authoritative. The Angular client retains the request ID for support. Error responses never contain a saved entity. The codes below are for version 2.

## Operations and access

| Code | Recovery |
| --- | --- |
| FACTOR_NOT_CONFIGURED, SSO_DISABLED | Ask the site operator to configure the matching provider or key. |
| FACTOR_EXPIRED, FACTOR_REQUIRED | Restart expired setup or enter a fresh authenticator code. |
| INVALID_PASSWORD, INVALID_EMAIL, INVALID_BRANCH, ACCOUNT_CHANGED | Verify staff details or refresh the staff page. |
| BRANCH_FORBIDDEN, ACTION_FORBIDDEN | Use the assigned branch and permitted action. |
| PAYER_BALANCE_EXCEEDED, ALLOCATION_INVALID, PAYMENT_METHOD_INVALID, NO_OWNER_BALANCE | Refresh balances and verify receipts for both payers. |
| LOT_COST_REQUIRED, LOT_ALREADY_VALUED | Review the receiving branch and its recorded unit cost. |
| PERIOD_CLOSED, INVALID_DATE_RANGE | Select an open date or shorten the range. |
| PROFILE_REQUIRED, PROFILE_INCOMPLETE, PROFILE_DATE_CONFLICT, REGISTRATION_FORMAT, MARKET_UNSUPPORTED | Verify the branch, registration format and effective date. |
| REVIEW_MISSING, REVIEW_REQUIRED, ALREADY_REVIEWED, FILING_ROUTE_INVALID, INVALID_IRN, PRESCRIPTION_REVIEW_REQUIRED | Check the exact document version, route and external evidence. |
| EXCHANGE_EXISTS, SOURCE_CHANGED, LEASE_EXPIRED | Inspect the current source and job before continuing. |
| INVALID_RESOURCE, RESOURCE_ID_INVALID, REPORT_MISMATCH, CLAIM_MISMATCH | Verify response format, uniqueness, patient and original resource. |
| INVALID_PROVIDER_RECEIPT, CHECKOUT_MISMATCH, INVALID_CHECKOUT | Reconcile the test provider response. Never book a test payment. |

## Hospital workflows

| HTTP | Code | Recovery |
| --- | --- | --- |
| 400 | INVALID_READING, READING_REQUIRED | Enter a numeric measurement using the indicated units. |
| 400 | INVALID_DAY, INVALID_TIMESTAMP, CONTACT_CONSENT_REQUIRED | Choose an available date or time, or check the reminder consent and channel. |
| 400 | ALERT_REVIEW_REQUIRED, REASON_REQUIRED, INVALID_NOTE | Review alerts or provide the required reason. |
| 403 | ACTION_FORBIDDEN | Use a staff member authorised for the action. |
| 404 | NOT_FOUND | Check the record or request a replacement booking code. |
| 409 | BOOKING_CHANGED, APPT_SLOT_UNAVAILABLE | Refresh available times. Obtain a new code if the appointment changed. |
| 409 | VISIT_PATIENT_MISMATCH, VISIT_ALREADY_ADMITTED, VISIT_HAS_STAY | Check the patient, appointment and linked inpatient record. |
| 409 | ALERTS_CHANGED, DUPLICATE_PRESCRIPTION, PRESCRIPTION_EXPIRED | Review the patient's alerts and active orders with the veterinarian before proceeding. |
| 409 | UNSIGNED_ENCOUNTER, VISIT_WORK_PENDING, SIGNED_RECORD_LOCKED, ACTION_UNAVAILABLE | Reload the visit, resolve outstanding items or use a signed addendum. |

## Paging, clinical signatures and service recovery

| HTTP | Code | Recovery |
| --- | --- | --- |
| 400 | INVALID_PAGE, INVALID_PAGE_SIZE, INVALID_SEARCH, INVALID_FILTER, INVALID_SECTION | Correct the indicated field. Invalid query syntax returns INVALID_REQUEST. |
| 400 | AMENDMENT_REASON_REQUIRED | Include the reason for changing a signed record. |
| 409 | SIGNED_RECORD_LOCKED | Keep the patient and use an allowed amendment state. |
| 429 | RATE_LIMITED | Wait for Retry-After when supplied. Sign-in throttling has a separate window. |
| 503 | NOT_READY, DATABASE_BUSY, DATABASE_UNAVAILABLE | Retry reads with a delay. Confirm writes before resubmission. |
| 504 | REQUEST_TIMEOUT | Check the outcome and reuse the same command key for the identical action. |

## Recovery examples

| Code | Action |
| --- | --- |
| APPT_SLOT_UNAVAILABLE | Select a different time, room or clinician and resubmit. |
| OUTSIDE_DOCTOR_SHIFT | Choose an available shift at that site. |
| VERSION_CONFLICT | Reload the current revision and reconcile the draft. |
| ENCOUNTER_ALREADY_EXISTS | Open the saved encounter for that visit. |
| INSUFFICIENT_STOCK | Check the selected site, expiry and remaining stock. |
| PAYMENT_EXCEEDS_BALANCE | Check the outstanding invoice amount. |
| IDEMPOTENCY_KEY_REUSED | Use a new key only when starting a distinct command. |
| REQUEST_PENDING | Verify whether the original operation completed before retrying. |

## Database business rules

These identifiers come from explicit rule calls in migration 0013. Application-only conditions are listed in the next section.

| Code | HTTP |
| --- | --- |
| ACTION_FORBIDDEN | 403 |
| APPOINTMENT_CANCELLED | 409 |
| APPT_SLOT_UNAVAILABLE | 409 |
| BATCH_MISMATCH | 400 |
| BLOOD_UNIT_INVALID | 400 |
| CHECK_IN_REQUIRED | 409 |
| CLAIM_BALANCE_CHANGED | 409 |
| CLAIM_EXCEEDS_BALANCE | 400 |
| CLINICIAN_INVALID | 400 |
| COMMISSION_INVALID | 400 |
| CURRENCY_MISMATCH | 400 |
| DEPOSIT_INVALID | 400 |
| DEPOSIT_METHOD_INVALID | 400 |
| DISPENSE_EXCEEDS_ORDER | 409 |
| DURATION_INVALID | 400 |
| ENCOUNTER_ALREADY_EXISTS | 409 |
| EXPIRED | 400 |
| FORBIDDEN | 403 |
| INSUFFICIENT_STOCK | 409 |
| INVALID_BRANCH | 400 |
| INVALID_DATE | 400 |
| INVALID_DATE_RANGE | 400 |
| INVALID_FIELDS | 400 |
| INVALID_ID | 400 |
| INVALID_LINE | 400 |
| INVALID_MASTER | 400 |
| INVALID_MONEY | 400 |
| INVALID_NUMBER | 400 |
| INVALID_OPTION | 400 |
| INVALID_OWNER | 400 |
| INVALID_PATIENT | 400 |
| INVALID_STAFF | 400 |
| INVALID_TIMESTAMP | 400 |
| INVALID_TIME_RANGE | 400 |
| INVALID_URL | 400 |
| INVALID_VALUE | 400 |
| INVALID_VISIT_LINK | 400 |
| INVOICE_TOTAL_INVALID | 400 |
| ITEM_EXPIRED | 400 |
| LINES_REQUIRED | 400 |
| LINE_QUANTITY_INVALID | 400 |
| LINK_UNAVAILABLE | 409 |
| LOCAL_RATE_REQUIRED | 400 |
| MICROCHIP_ASSIGNED | 409 |
| NOT_FOUND | 404 |
| NO_RESERVED_HOURS | 409 |
| OBSERVATION_TOO_EARLY | 400 |
| OFFER_EXPIRED | 409 |
| OFFER_EXPIRY_INVALID | 400 |
| ORDER_BALANCE_INVALID | 409 |
| ORDER_CHANGED | 409 |
| OUTSIDE_DOCTOR_SHIFT | 409 |
| OWNERSHIP_CHANGED | 409 |
| PAYMENT_EXCEEDS_BALANCE | 409 |
| PAYROLL_INVALID | 400 |
| PLAN_UNAVAILABLE | 409 |
| QUEUE_NOT_COMPLETED | 409 |
| RATE_AMBIGUOUS | 409 |
| RATE_DATE_DUPLICATE | 409 |
| RATE_DISCOUNT_INVALID | 400 |
| RATE_TAX_INVALID | 400 |
| REFUND_EXCEEDS_BALANCE | 409 |
| REQUIRED | 400 |
| RESOURCE_UNAVAILABLE | 409 |
| RETURN_EXCEEDS_DISPENSED | 409 |
| SAME_OWNER | 400 |
| SAME_PATIENT | 400 |
| SHARED_PAYER_INVALID | 400 |
| SHARE_EXPIRY_INVALID | 400 |
| SHIFT_DURATION_INVALID | 400 |
| SHIFT_HAS_BOOKINGS | 409 |
| SHIFT_OVERLAP | 409 |
| TARIFF_INVALID | 400 |
| TIMECARD_INVALID | 400 |
| TRANSFER_DESTINATION_INVALID | 400 |
| UNIT_EXPIRED | 400 |
| UNIT_UNAVAILABLE | 409 |
| UNKNOWN_FIELD | 400 |
| VERSION_CONFLICT | 409 |
| VISIT_COMPLETED | 409 |
| VISIT_HAS_WORK | 409 |
| VISIT_IDENTITY_LOCKED | 409 |
| VISIT_PATIENT_INVALID | 400 |
| VISIT_PATIENT_MISMATCH | 409 |
| VISIT_SOURCE_MISMATCH | 409 |

## Additional application and gateway codes

- `AFTER_DISCHARGE`
- `ALREADY_ADMITTED`
- `ALREADY_DISCHARGED`
- `AMOUNT_NOT_ALLOWED`
- `BAD_GATEWAY`
- `BED_OCCUPIED`
- `BEFORE_ADMISSION`
- `CARE_PENDING`
- `CHECKLIST_INCOMPLETE`
- `CONCURRENT_CHANGE`
- `CONFLICT`
- `CSRF`
- `DATA_TOO_LARGE`
- `DATE_IN_FUTURE`
- `DUPLICATE_RECORD`
- `DUPLICATE_REFERENCE`
- `FOLLOW_UP_UNASSIGNED`
- `GATEWAY_TIMEOUT`
- `HANDOVER_ALREADY_ACCEPTED`
- `IDEMPOTENCY_KEY_REUSED`
- `INTERNAL_ERROR`
- `INVALID_ACTION`
- `INVALID_ALERTS`
- `INVALID_AMOUNT`
- `INVALID_BODY`
- `INVALID_BOOLEAN`
- `INVALID_CODE`
- `INVALID_CREDENTIALS`
- `INVALID_IDEMPOTENCY_KEY`
- `INVALID_INTERVAL`
- `INVALID_PARENT`
- `INVALID_PERCENTAGE`
- `INVALID_PHOTO`
- `INVALID_REFERENCE`
- `INVALID_REPEAT_COUNT`
- `INVALID_REQUEST`
- `INVALID_RESULT_TRANSITION`
- `INVALID_SEARCH`
- `INVALID_STATUS`
- `INVALID_TYPE`
- `INVALID_VERSION`
- `INVALID_WEIGHT`
- `LAST_ACTIVE_SPECIES`
- `MASTER_DUPLICATE`
- `MASTER_HAS_DEPENDENTS`
- `METHOD_NOT_ALLOWED`
- `OUTCOME_ALREADY_RECORDED`
- `PAYLOAD_TOO_LARGE`
- `RATE_LIMITED`
- `REQUEST_PENDING`
- `SERVICE_UNAVAILABLE`
- `TASK_LIMIT_REACHED`
- `TIME_IN_FUTURE`
- `TOKEN_ALREADY_EXISTS`
- `TOO_LONG`
- `UNAUTHENTICATED`
- `UNSUPPORTED_MEDIA_TYPE`
- `UNSUPPORTED_VERSION`
- `VALIDATION`

## Client-only conditions

- NETWORK_UNAVAILABLE indicates a transport interruption.
- INVALID_RESPONSE indicates an unexpected or malformed success envelope.
- REQUEST_FAILED indicates an unrecognized error response.

## Success codes

OK, SAVED, SIGNED_IN, APPT_CREATED and WORK_SAVED indicate successful requests. A 204 logout does not carry a body.

## Branch accounting

| HTTP | Codes | Recovery |
| --- | --- | --- |
| 400 | INVALID_STATEMENT, INVALID_MATCH, INVALID_MONEY, INVALID_NOTE, INVALID_REFERENCE, INVALID_ACCOUNTS | Check the indicated field, currency precision and file format. |
| 403 | BRANCH_FORBIDDEN, FORBIDDEN | Use an authorized branch and role. |
| 409 | DUPLICATE_STATEMENT, DUPLICATE_POSTING, VERSION_CONFLICT, CURRENCY_MISMATCH | Reload and verify prior activity before retrying. |
| 409 | BANK_MATCH_MISMATCH, BANK_LINE_LOCKED, INVALID_BANK_DAY, BANK_NOT_RECONCILED, BANK_PERIOD_CLOSED | Review statement dates, outstanding postings and closing balances. |
| 409 | NOT_REVERSIBLE, SUPPLIER_BALANCE_EXCEEDED | Recheck the original posting or payable. |

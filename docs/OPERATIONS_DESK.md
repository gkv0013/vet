# Branch operations and external exchange

This evaluation uses fictional records. Default Compose starts no provider worker. An internal posting, provider test acknowledgement, submitted claim and verified clinical result are four different events.

## Upgrade and find the desk

1. Back up the database and private configuration separately. Retain the current password and keys.
2. Fresh installations generate random keys. On an existing demo run `python scripts/configure_demo.py --add-keys` once. It appends missing keys only. Preserve VET_MFA_KEY with the deployment secrets. A different key changes every enrolled authenticator seed.
3. Run `Start-Veterinary.cmd` or `docker compose up --build -d`. Check `docker compose ps -a` for the migration exit and API readiness. Keep the database volume.
4. Sign in and open **Operations desk** in the sidebar. Choose a branch and apply the filters. Switch to **العربية** for the desk's Arabic controls and right-to-left layout. Names, clinical text, provider vocabulary and some shared controls retain their original language.

## Staff and security

Administrators use **Staff access** to create non-admin identities, end other users' sessions, disable accounts or reissue unused invitations. Share the one-time code privately within 24 hours. Use **Activate staff invitation** on the sign-in page. Keep assigned roles and emails unique to each person. For branch restriction choose a non-admin role and the relevant branch. A scoped account can use its permitted desk sections and self-service security only. Unrestricted accounts retain their normal clinic permissions.

Use **My security** with a compatible authenticator supporting SHA256, six digits and a 30-second step. Enter the setup key manually, confirm within ten minutes and use a fresh code on the next login. Enrolment revokes other sessions. Do not enable this on the only administrator without a recovery plan. Save the eight recovery codes privately when displayed. After losing a device, use one unused code with the account password to sign in and another to start authenticator replacement. Existing codes are replaced when the new authenticator is confirmed. If no factor remains, use the site’s verified account recovery procedure.

The optional `identity` profile serves one configured issuer and clinic per deployment. Configure HTTPS, COOKIE_SECURE=true, PUBLIC_ORIGIN, OIDC_ISSUER, OIDC_TENANT, OIDC_CLIENT_ID, OIDC_CLIENT_SECRET, OIDC_STATE_KEY and VET_SSO_KEY. Use distinct random keys of at least 32 bytes. Register the exact public callback path `/connect/callback`. Run `docker compose --profile identity up --build -d`. Provision an OIDC subject and matching email under **Staff access**. The broker expects a signed ID token with verified email and MFA evidence in amr. Sign-in rejects unmapped identities and keeps provider tokens out of application URLs. Verify discovery, claims, revocation and failure handling with the chosen identity provider before rollout.

## Additional desk sections

See [the workflow guide](DELIVERY_STATUS.md) for clinical, stock, payroll, finance and owner access examples and release limits.

## Finance and inventory

| Section | Action and scope |
| --- | --- |
| Receivables | `allocate` sets total insurer responsibility, including insurance receipts already posted. `collect` records an actual payment with amount, method and reference. A split also constrains the original cashier workflow. |
| Tariffs | Review effective branch, payer, species and clinician pricing in the selected range. Clinic-wide staff can open the existing rate editor. |
| Commissions | An administrator can `approve` a pending earning. Billing or an administrator can `settle` approved earnings to internal payroll clearing. |
| Stock value | Review remaining units and expiry. Use `cost` to assign a receiving-currency unit cost to a transferred lot before issue. This is a one-time posting. No automatic forex feed is used. |
| Trial balance | Review debit, credit and net change for each account over the selected dates. Period figures are branch-wide. Outstanding balances cover all open invoices. |
| Cash close | An administrator enters the completed local business day, opening cash, physical count and note. `close` records expected cash and variance and prevents another close or backdated postings to that day. |

Reconcile opening inventory, existing postings, bank settlements, tax handling and payroll against the site's accounting records. Historical transactions are not automatically restated by this upgrade.

## Country review

First create a branch in the existing branch setup with matching country and currency. The default tenants cover India and the UAE. Create Saudi and UK branches for those markets. Under **Country review** an administrator uses `profile` to save a registered name, address, number, locale and effective date. Profiles are append-only. Use a date that covers the document and review each new version separately.

| Branch | Currency and local time | Evidence route |
| --- | --- | --- |
| India | INR, Asia/Kolkata | GST review or external IRN with 64 hexadecimal characters |
| UAE | AED, Asia/Dubai | VAT review or ASP acknowledgement |
| Saudi Arabia | SAR, Asia/Riyadh | Reporting or Clearance reference |
| UK | GBP, Europe/London | VAT review |

Use `review` to record evidence and notes. Prescribers can review only their own eligible prescriptions, with professional registration, recorded route, frequency and validity. The system stores evidence with the branch profile. It cannot establish registration validity, country-specific prescribing authority or tax applicability. Confirm those separately.

For a reviewed invoice, **UBL review XML** generates a generic unsigned UBL 2.1 Invoice with the reviewed supplier, a fictional customer, decimal line totals, tax and remaining amount. It is for exchange testing. No authority submission, IRN issuance, country signature, QR generation, Peppol certification or jurisdiction-specific schema validation takes place.

## Sandbox and file exchanges

**Send & export** lists eligible sources. `queue` creates a version-bound job. Under **Exchange log** inspect the state, refresh after external work and investigate uncertain outcomes before any manual action. A changed source or disabled account blocks processing. Cancel only eligible unprocessed jobs. A definite rejection allows a bounded retry. A missing response never proves payment or delivery.

* For a processing laboratory order, export the FHIR R4 ServiceRequest. Import a final DiagnosticReport with a unique id, matching subject, one basedOn reference to that ServiceRequest and a nonempty conclusion. Select the priority. The result stays in review until authorised by a clinician.
* For an authorised claim, export the FHIR R4 Claim. Import an active ClaimResponse with a unique id, matching patient, request reference and outcome of complete or error. Inspect that outcome in the job. Submission leaves adjudication and collection to staff.
* Use fictional identifiers and files. These are constrained file exchanges. The implementation does not connect a physical analyser, validate a payer's full implementation guide or send a claim to a clearinghouse.

Enable the optional `sandbox` profile only in a dedicated test deployment. Use TEST_TENANT and VET_BRIDGE_KEY and then configure at least one test provider. Run `docker compose --profile sandbox up --build -d` after configuration. Disable with `docker compose --profile sandbox stop sandbox`. Use private environment configuration and never commit actual credentials.

* Email tests require EMAIL_TEST_ENABLED=yes and SENDGRID_TEST_KEY. The [SendGrid sandbox](https://www.twilio.com/docs/sendgrid/for-developers/sending-email/sandbox-mode) validates a fixed email with fictional .invalid addresses. Only HTTP 200 counts as sandbox validation.
* SMS tests require SMS_TEST_ENABLED=yes, TWILIO_TEST_SID and TWILIO_TEST_TOKEN from [Twilio test credentials](https://www.twilio.com/docs/messaging/tutorials/automate-testing). Never use live credentials. The adapter uses a test sender and a fixed fictional destination. Both channels use constant content, ignore owner contacts and keep the source message queued. Never treat a successful validation as delivery.
* Stripe requires STRIPE_TEST_KEY beginning with sk_test_ and a fixed HTTPS TEST_RETURN_URL. The adapter posts only an opaque job reference, amount, currency and generic label. It polls the same test session, checks the amount, currency, reference and test flag, and never posts a receipt.
* WhatsApp requires a Meta test phone ID in META_TEST_PHONE_ID, its test token in META_TEST_TOKEN, a supported version in META_VERSION and one approved test recipient in META_TEST_TO using digits only. Set META_TEST_APPROVED=yes only after confirming permission to send the hello_world template. No source message text, clinical data or patient number is sent. Provider acceptance leaves the clinic message undelivered.

## Operating checks

Use `docker compose --profile monitoring up -d monitor` for loopback Prometheus on port 9090. Check targets and alert rules for unavailable replicas, server errors, slow requests, pool saturation and deadlocks. Connect the deployment's alert receiver separately. Forward only the minimal request log fields to an approved logging system. Keep API, database and worker endpoints private.

Run `docker compose --profile backup run --rm backup --once` for a local dump. With an independently provisioned encrypted restic repository, set RESTIC_REPOSITORY and RESTIC_PASSWORD_FILE and run `python scripts/archive.py <verified.dump>`. The script verifies the companion SHA256, creates a tagged snapshot, restores it to a temporary directory and compares digests. CI uses a temporary local repository. Test independent off-site restoration and recovery times before rollout. See [release checks](RELEASE_CHECKS.md).

## Specification references

* [India invoice rules](https://cbic-gst.gov.in/gst-invoice-rules.html), [Saudi e-invoicing](https://zatca.gov.sa/en/E-Invoicing/Introduction/Guidelines/Documents/E-Invoicing_Detailed__Guideline.pdf), [UAE providers](https://mof.gov.ae/en/about-us/initiatives/einvoicing/einvoicing-accredited-service-providers-asps/), [UK VAT](https://www.gov.uk/guidance/vat-guide-notice-700) and [UK veterinary medicines](https://www.gov.uk/guidance/retail-of-veterinary-medicines)
* [OASIS UBL](https://docs.oasis-open.org/ubl/os-UBL-2.1/UBL-2.1.html), [DiagnosticReport](https://hl7.org/fhir/R4/diagnosticreport.html) and [ClaimResponse](https://hl7.org/fhir/R4/claimresponse.html)
* [Stripe Checkout](https://docs.stripe.com/api/checkout/sessions/create), [WhatsApp](https://developers.facebook.com/documentation/business-messaging/whatsapp/overview), [OpenID Connect](https://openid.net/specs/openid-connect-core-1_0.html) and [TOTP](https://www.rfc-editor.org/rfc/rfc6238.html)

# Implementation decisions

## 2026-12-13 — first executable release

- The application uses an Angular staff workspace, a Rust/Axum API and worker, SQLx and PostgreSQL. It is a modular application with a single transactional database per regional deployment.
- The first executable release prioritizes the inpatient workflow while keeping every identified product module in a navigable coverage catalog. The 60 module registers are not a claim that every specialist operation or external interface is production validated.
- Authentication for this local release uses Argon2 password verification and opaque server-side sessions. This is a deliberate first-release change from the proposed OIDC browser-session integration. OIDC/SSO and professional credential verification remain rollout work; passwords and session tokens are never stored in the browser's localStorage.
- Demo data and demo users are created only when DEMO_MODE is explicitly enabled. The generated local configuration binds the web entry point to localhost and uses non-secure cookies only for that local HTTP deployment. A hosted release requires HTTPS, secure cookies, an explicit audience and a production identity/provisioning plan.
- Administrative rights do not imply clinical authority. Clinical assessment and relevant authorizations are veterinary-role commands. Care outcomes remain independently recorded facts, and task completion does not change the clinician-assigned condition.
- Generic module records document or register a workflow. They cannot substitute for controlled prescriptions, actual medicine administration, financial settlement, fiscal submission, stock ledger posting, signed certificates or append-only audit events.
- Innovations are deterministic operational aids: an attention queue, a shift summary, visible missing-care-plan cases, and discharge preparation. They do not diagnose an animal or infer that missing observations are normal.
- Region, country policy and presentation language remain separate. A bilingual/RTL interface demonstration is not a verified translation of clinical content or certification for India, UAE, Saudi Arabia or any other jurisdiction.
- API and database tests must use a non-superuser runtime database role so row-policy checks are meaningful. Migration credentials are kept separate from runtime credentials.
- No real owners, animals, contact information, payments, emails, prescriptions or fiscal submissions are used in automated tests.

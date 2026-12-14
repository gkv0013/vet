# Veterinary Workspace release checks

## Checks on every test branch

The verification workflow runs the locked Rust build, formatting, Clippy, Rust tests, Angular tests and production build. It creates an isolated Docker stack and exercises its HTTP API, both supported API response formats, tenant boundaries, roles and Chromium journeys. The Compose API runner on GitHub also runs a mandatory restricted-role check through the database container, without exposing PostgreSQL on the host.

The SQL suite applies all migrations in a disposable transaction, exercises signed revisions and traverses 505 active and 505 discharged stays with outstanding work. Additional checks cover connected visits, role-filtered workspaces and posting rules. The recovery drill creates a separate temporary database, restores a fresh archive, compares counts for clinical versions, owners, registers, audit history, branch actions, household grants and policies, checks that video handshakes were excluded, then restarts the API and worker. The runner removes only its randomly named test database. Tests use fictional data.

## Operating limits and alerts

- Check `/api/health` for process liveness and `/api/ready` for database readiness. Monitor Compose health for the database, API, web, worker and optional backup services. A worker heartbeat older than 90 seconds is unhealthy. Pending outbox work older than two minutes produces a warning. Internal bookkeeping does not confirm external delivery.
- The administrator endpoint `/api/operations` exposes the oldest pending age, pending count and aggregate pool utilization. Monitor persistent pool exhaustion, slow requests and 429/5xx rates. Collect status, duration and opaque request IDs. Keep request URLs, inputs, medical content, credentials and response bodies out of logs. Configure the operator's alert destination separately.
- The API defaults to 16 database connections per instance. `API_POOL_SIZE` is constrained to 2–128. Reserve additional connections for workers, notifications, migrations, backups and administration. The pool waits eight seconds, a database lock waits three seconds and queries have a 15-second statement limit. The API response deadline is 25 seconds. The browser waits 30 seconds. Reconcile uncertain mutations before retrying with the original command key.
- The reverse proxy allows 60 requests per second per source address with 120 burst requests. Re-evaluate the policy behind shared proxies. The login limit is separate. Master options share only concurrent requests within one session. Clinical results stay out of persistent browser caches.
- The isolated CI concurrency sample runs three batches of 64 reads at 16, 32 and then 4 workers to exercise pool contention and recovery. Chromium warms the settings and whiteboard routes, then compares retained heap, DOM nodes and listeners after eight round trips and garbage collection. The regression limits are 8 MiB, 2,000 nodes and 300 listeners. These are short checks in a small environment. The operations screen retrieves bounded chunks and assembles role-visible references in memory for totals and linked workflows. Measure that memory cost on the intended deployment.

## Scheduled local backups

The backup service is opt-in. Use a private, writable `backups` directory mounted for the image's postgres user. On Linux configure directory ownership for that user before starting. Run `docker compose --profile backup up -d backup` and check `docker compose --profile backup ps`. The first run is immediate. The default interval is 86,400 seconds. Set `BACKUP_INTERVAL_SECONDS` to at least 300. The health check allows 15 minutes beyond the interval. Each successful dump has a SHA-256 sidecar and a verified archive listing. The service does not delete old archives.

For recovery, verify the checksum before restoring. Prepare an empty isolated PostgreSQL 17 database with the same owner and runtime roles as the source. Use `pg_restore --single-transaction --exit-on-error --dbname=<empty_recovery_database> <verified_archive>`. Check policy counts, tenant separation under the restricted role, signed history, audit rows, patient counts and application readiness. Compare against the source and record elapsed time and the latest recoverable event. Never overwrite a live clinic during a drill.

## Operations acceptance

Run `python -m unittest discover -s tests -p test_sandbox.py` without credentials. The disposable workflow also checks the optional images, Prometheus rules, isolated encrypted archive restore and the branch desk in Chromium. The synthetic database cases include four registration profiles, ledger balance, a reviewed UBL export, duplicate and stale exchanges, the unsigned diagnostic review and claim submission.

The 60-second push workflow desk sample reads six projections at up to 40 requests per second. It captures p95, p99, database deadlock delta, process memory and a query plan. For a longer test, select Run workflow with the soak option or repeat with `python scripts/run_api_tests.py --desk-load-seconds 1800` on the default disposable local demo only. This command writes test fixtures. Compare several runs at representative data volumes. A short run cannot establish capacity or the absence of memory leaks.

## Alert and archive checks

With the backup and monitoring profiles active, run `python scripts/operations_watch.py --once`. Verify RESTIC_REPOSITORY and RESTIC_PASSWORD_FILE point to the intended test repository and protected key. Configure VET_ALERT_WEBHOOK only for an approved HTTPS receiver. The watcher reports alert names and transitions. Keep the webhook out of logs. Run without --once under a supervisor for polling. Verify failure and resolution delivery in staging. Test a remote restore independently.

## Before clinical deployment

Set approved retention, encrypted off-host storage, independent access controls, alert routing and recovery targets. Test restoration from that off-host copy. Agree on expected peak concurrency and acceptable tail latency. Exercise sustained multi-clinic traffic, overload and recovery in staging, including simultaneous same-slot bookings, interrupted saves and long browser sessions. Record error rates, p95 and p99 latency, deadlocks, memory growth and pool waits. Validate the role matrix and signed-record workflows with the clinic. Production traffic, alert delivery and external disaster recovery require evidence from that environment.

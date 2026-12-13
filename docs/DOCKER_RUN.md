# Docker launch

## Current verification status — 13 December 2026

The application has Docker build files and a Compose deployment. The official Docker Compose v5.8.1 CLI successfully parsed and validated `compose.yaml`, including all five services. Its release binary was checked against the publisher's SHA-256 checksum.

An actual `compose up --build -d` attempt stopped before building or starting containers:

```text
permission denied while trying to connect to the docker API at unix:///var/run/docker.sock
```

The current execution workspace has no accessible Docker engine or daemon socket. Standard rootless Docker prerequisites are also missing (`newuidmap` and `newgidmap`), and this session does not permit privilege escalation. No system permissions were changed. **No successful container build, container startup, or test against containers is claimed.** The earlier native application test results remain in `TEST_REPORT.md`; they are not Docker execution results.

Machine-readable configuration/startup evidence is in `evidence/docker-launch-attempt.json`. All **six launcher tests passed**, covering missing tools, inaccessible engine diagnostics without secret disclosure, modern Compose versions, existing configuration preservation, readiness timeout, and a local HTTP login/cookie/whiteboard/logout sequence. Evidence is in `evidence/docker-launcher-checks.json`; these tests use controlled local services and do not run containers. The resolved Compose checks in `evidence/docker-config-checks.json` also passed.

## Run on a Docker-enabled computer

Use Docker Desktop in Linux-container mode on Windows/macOS, or Docker Engine with the Compose plugin on Linux. Python 3.10 or later is also required. Start Docker before opening a terminal in the extracted `veterinary-app` folder.

**Windows:** double-click `Start-Veterinary.cmd`, or open PowerShell in the extracted project folder and run:

```powershell
.\Start-Veterinary.cmd --verify
```

The Windows file locates Python and keeps its console open when finished. It does not install software or change Windows settings. Its wrapper has been reviewed here; execution on Windows and against Docker Desktop remains to be performed on your PC.

**Direct Python command** (Windows, macOS or Linux):

```sh
python scripts/start_docker.py
```

Use `python3` if that is your Python command. The launcher checks the engine, creates demo configuration only if it does not exist, builds images, starts the stack in the background, and waits for the web entry point and API. It then signs in and reads the inpatient whiteboard through Nginx. It does not print passwords or report successful startup before the smoke checks pass.

After success, open **http://localhost:8080** (or the `WEB_PORT` configured for this deployment):

| Sign-in field | Value |
| --- | --- |
| Clinic code | `demo` for India; `demo2` for UAE |
| Veterinarian email | `doctor@demo.vet` |
| Password | The `DEMO_PASSWORD` value in your local `.env` file |

To start and additionally run the API integration suite:

```sh
python scripts/start_docker.py --verify
```

This optional suite creates fictional test records. Use it with a demonstration database. Browser tests remain available through `scripts/run_browser_tests.py` after installing `tests/requirements.txt` and Playwright Chromium, as described in the main README.

## Services

| Service | Purpose | Expected state after launch |
| --- | --- | --- |
| `database` | PostgreSQL 17 with a persistent named volume | Running, healthy |
| `migrate` | Applies schema and seeds fictional demo records | Exited with code 0 |
| `api` | Rust/Axum application with a restricted database role | Running |
| `worker` | Internal outbox processing | Running |
| `web` | Production Angular files and Nginx API proxy | Running |

The database healthcheck uses TCP at `127.0.0.1`, so it waits for the final PostgreSQL server rather than the temporary initialization socket. API and worker startup depend on a successful migration. Only the web service is published, on the host's loopback interface. A VPS deployment therefore needs access through that host or an intentionally configured secure entry point before it can be used remotely.

## Operate the stack

```sh
# Inspect all services, including the completed migrator
docker compose ps -a

# Inspect startup errors
docker compose logs --tail=100 database migrate api web worker

# Stop and remove containers; retain the database volume
docker compose down

# Start again and recheck application readiness
python scripts/start_docker.py
```

Keep the generated `.env` alongside the existing database volume. Regenerating its passwords does not rotate passwords already stored in PostgreSQL. Do not add `-v` to the stop command unless you intentionally want to delete the database.

## Reference

- [Official PostgreSQL entrypoint](https://github.com/docker-library/postgres/blob/master/docker-entrypoint.sh): the initialization server listens on a Unix socket before the final server starts.
- [Docker rootless prerequisites](https://docs.docker.com/engine/security/rootless/): supported non-root installation requires the UID/GID mapping helpers and other host prerequisites.

## Remaining execution check

On a machine with an accessible Docker engine, run the launcher with `--verify`, then the browser journeys if required. Record the resolved image IDs and the actual test results from that run. Configuration validation and launcher tests cannot establish that registry pulls, image builds, container networking and the inpatient workflows work together under Docker.

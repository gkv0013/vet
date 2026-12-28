"""Bounded read-only sampler for the disposable local Docker demo."""
import argparse
import os
import time
from concurrent.futures import ThreadPoolExecutor
from math import ceil

from api_integration import ApiClient
from verify_stack import compose, database


def metrics():
    output = compose("exec", "-T", "api", "curl", "-fsS", "--max-time", "5",
                     "http://127.0.0.1:8080/api/internal/metrics")
    values = {name: int(value) for name, value in (line.split() for line in output.decode().splitlines())}
    status = compose("exec", "-T", "api", "cat", "/proc/1/status").decode()
    rss = int(next(row.split()[1] for row in status.splitlines() if row.startswith("VmRSS:")))
    return values["vet_deadlocks_total"], rss


def sample(duration):
    if os.environ.get("DEMO_MODE") != "true" or not 5 <= duration <= 7200:
        raise RuntimeError("Use only a disposable demo stack and a 5–7200 second duration.")
    client = ApiClient("http://127.0.0.1:8080")
    client.login("demo", "admin@demo.vet", os.environ["DEMO_PASSWORD"])
    queries = ["balances", "trial", "rates", "stock", "documents", "jobs",
               "clinic:patient", "clinic:receipt", "clinic:procurement", "clinic:contacts",
               "supply:orders", "settlements:credits"]
    before, initial = metrics()

    def worker(index):
        local = client.clone()
        timings = []
        stop = time.monotonic() + duration
        while time.monotonic() < stop:
            area = queries[(len(timings) + index) % len(queries)]
            start = time.monotonic()
            clinic = ":" in area
            if clinic:
                module, action = area.split(":", 1)
                path = "/api/clinic/query" if module == "clinic" else f"/api/expansion/{module}/query"
                response = local.request("POST", path,
                    {"action": action, "branch": client.tenant["id"]}, timeout=5)
            else:
                response = local.request("GET", f"/api/desk?section={area}&size=10", timeout=5)
            elapsed = time.monotonic()-start
            if (response.status != 200 or (not clinic and response.body["branch"] != client.tenant["id"])
                    or len(response.body["items"]) > (50 if clinic else 10)):
                raise RuntimeError(f"Unexpected bounded read for {area}, HTTP {response.status}")
            timings.append(elapsed * 1000)
            time.sleep(max(0, .2-elapsed))
        return timings

    with ThreadPoolExecutor(max_workers=8) as pool:
        timings = sorted(ms for batch in pool.map(worker, range(8)) for ms in batch)
    after, final = metrics()
    p95, p99 = [timings[ceil(p*len(timings))-1] for p in (.95, .99)]
    print(f"Desk sample {len(timings)} reads in {duration}s, p95 {p95:.1f}ms, p99 {p99:.1f}ms, "
          f"RSS {initial} to {final} KiB, deadlock delta {after-before}", flush=True)
    if before != after or p99 > 3000 or len(timings) < 8*duration:
        raise RuntimeError("Check slow requests, pool contention and database locks")
    plan = database('PGPASSWORD="$VET_DB_PASSWORD" psql -X -q -h 127.0.0.1 -U vet_runtime -v ON_ERROR_STOP=1 "$POSTGRES_DB"',
             data=f"""BEGIN;
             SET LOCAL app.tenant_id='{client.tenant["id"]}';
             EXPLAIN (ANALYZE,BUFFERS) SELECT id,due FROM desk_balances
               WHERE tenant_id=current_setting('app.tenant_id')::uuid
                 AND branch=current_setting('app.tenant_id')::uuid AND due>0 ORDER BY created,id LIMIT 25;
             ROLLBACK;""".encode())
    for line in plan.decode().splitlines():
        if "Scan" in line or "Execution Time" in line or "Buffers:" in line:
            print(line.strip()[:140])
    client.request("POST", "/api/auth/logout", {})


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seconds", type=int, default=15)
    sample(parser.parse_args().seconds)

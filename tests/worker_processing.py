#!/usr/bin/env python3
"""Verify concurrent internal outbox workers and restart without repeated processing."""
import json
import os
from pathlib import Path
import subprocess
import time
import uuid
from api_integration import ApiClient, load_settings
from database_isolation import sql

ROOT=Path(__file__).resolve().parents[1]

def main():
    env=load_settings()
    binary=env.get('VET_WORKER_BINARY',str(ROOT/'backend/target/debug/worker'))
    out=Path(env.get('VET_ARTIFACT_DIR',ROOT/'test-results'))
    out.mkdir(parents=True,exist_ok=True)
    api=ApiClient(env.get('VET_TEST_BASE_URL','http://127.0.0.1:8080'))
    api.login('demo','doctor@demo.vet',env['DEMO_PASSWORD'])
    tenant=api.tenant['id']
    ids=[]
    for index in range(8):
        response=api.request('POST','/api/owners',{'name':'Worker fixture '+uuid.uuid4().hex[:9],
                            'notes':'Fictional internal event verification'},key=str(uuid.uuid4()))
        if response.status!=200:
            raise RuntimeError('Could not create internal worker fixture')
        ids.append(response.body['id'])
    in_values=','.join("'"+value+"'" for value in ids)
    query=f"""BEGIN; SET LOCAL app.tenant_id='{tenant}';
      SELECT count(*),count(*) FILTER(WHERE processed_at IS NOT NULL),
      COALESCE(min(attempts),0),COALESCE(max(attempts),0)
      FROM outbox WHERE payload->>'entityId' IN ({in_values}); COMMIT;"""
    initial=sql(query)[0]
    processes=[]
    logs=[]
    started=time.monotonic()
    summary={'suite':'internal-worker','successful':False,'testsRun':3,'eventsCreated':len(ids),
             'externalDeliveryTested':False,'initial':initial}
    def stop_all():
        for process in processes:
            if process.poll() is None:
                process.terminate()
                try: process.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    process.kill(); process.wait(timeout=3)
        processes.clear()
    try:
        for index in range(2):
            log=(out/f'worker-{index}.log').open('w')
            logs.append(log)
            processes.append(subprocess.Popen([binary],env=env,cwd=ROOT,stdout=log,stderr=subprocess.STDOUT))
        deadline=time.monotonic()+40
        expected=f'{len(ids)}|{len(ids)}|1|1'
        while time.monotonic()<deadline:
            if any(process.poll() is not None for process in processes):
                raise AssertionError('An internal worker exited unexpectedly')
            observed=sql(query)[0]
            if observed==expected:
                break
            time.sleep(.25)
        else:
            raise AssertionError('Worker events did not reach one completed processing attempt within deadline')
        stop_all()
        summary['afterConcurrentWorkers']=observed
        log=(out/'worker-restart.log').open('w');logs.append(log)
        processes.append(subprocess.Popen([binary],env=env,cwd=ROOT,stdout=log,stderr=subprocess.STDOUT))
        time.sleep(3.5)
        after=sql(query)[0]
        if after!=expected:
            raise AssertionError('Restart changed already completed internal events')
        summary.update(successful=True,afterRestart=after,
                       checks=['API changes and internal outbox events persisted',
                               'Two concurrent workers each claim pending events without duplicate processing',
                               'Worker restart leaves processed event attempt counts unchanged'])
    except Exception as error:
        summary['error']=str(error)
    finally:
        stop_all()
        for log in logs:log.close()
        summary['durationSeconds']=round(time.monotonic()-started,3)
        (out/'worker-summary.json').write_text(json.dumps(summary,indent=2))
    print(json.dumps(summary))
    return 0 if summary['successful'] else 1

if __name__=='__main__':
    raise SystemExit(main())

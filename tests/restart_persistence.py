#!/usr/bin/env python3
"""Capture and compare clinical state across an operator-controlled service restart.

Run `python tests/restart_persistence.py before`, restart API/database, then run
`python tests/restart_persistence.py after`. Use only the disposable demo database.
"""
import hashlib
import json
import os
from pathlib import Path
import sys
from api_integration import ApiClient, load_settings

def main(mode):
    env=load_settings()
    api=ApiClient(env.get('VET_TEST_BASE_URL','http://127.0.0.1:8080'))
    api.login('demo','doctor@demo.vet',env['DEMO_PASSWORD'])
    content={}
    for route in ['owners','animals','whiteboard','follow-ups']:
        response=api.request('GET','/api/'+route)
        if response.status!=200:
            raise RuntimeError('Could not read persistence fixture: '+route)
        records=response.body['patients'] if route=='whiteboard' else response.body
        content[route]=sorted(records,key=lambda record:record['id'])
    digest=hashlib.sha256(json.dumps(content,sort_keys=True,separators=(',',':')).encode()).hexdigest()
    result={'sha256':digest,'counts':{key:len(value) for key,value in content.items()}}
    out=Path(env.get('VET_ARTIFACT_DIR',Path(__file__).resolve().parents[1]/'test-results'))
    out.mkdir(parents=True,exist_ok=True)
    before=out/'restart-before.json'
    if mode=='before':
        before.write_text(json.dumps(result,indent=2))
        print(json.dumps({'step':'before_restart',**result}))
        return 0
    previous=json.loads(before.read_text())
    success=result==previous
    summary={'suite':'restart-persistence','successful':success,'testsRun':1,
             'checks':['Owners, animals, active admissions and discharged follow-up content hashes match across restart'],
             'before':previous,'after':result}
    (out/'restart-summary.json').write_text(json.dumps(summary,indent=2))
    print(json.dumps(summary))
    return 0 if success else 1

if __name__=='__main__':
    if len(sys.argv)!=2 or sys.argv[1] not in ('before','after'):
        raise SystemExit('Usage: python tests/restart_persistence.py before|after')
    raise SystemExit(main(sys.argv[1]))

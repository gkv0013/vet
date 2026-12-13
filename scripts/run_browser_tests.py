#!/usr/bin/env python3
"""Run the real browser journeys using the local demo's private configuration."""
import argparse
import os
from pathlib import Path
import subprocess
import sys

root=Path(__file__).resolve().parents[1]
parser=argparse.ArgumentParser(description=__doc__)
parser.add_argument('--base-url',default='http://127.0.0.1:8080')
parser.add_argument('--env-file',type=Path,default=root/'.env')
parser.add_argument('--only',action='append',default=[],help='A named BrowserJourneys test method; repeat for several.')
args=parser.parse_args()
env=os.environ.copy()
if args.env_file.exists():
    for line in args.env_file.read_text().splitlines():
        if line.strip() and not line.lstrip().startswith('#') and '=' in line:
            key,value=line.split('=',1)
            env[key.strip()]=value.strip()
if not env.get('DEMO_PASSWORD'):
    sys.exit('Create the private demo configuration or supply DEMO_PASSWORD before testing.')
env['VET_BROWSER_BASE_URL']=args.base_url.rstrip('/')
raise SystemExit(subprocess.call([sys.executable,str(root/'tests/browser_flow.py'),*args.only],cwd=root,env=env))

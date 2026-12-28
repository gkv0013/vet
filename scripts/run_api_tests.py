#!/usr/bin/env python3
"""Run integration tests with a private .env file; never print its credentials."""
import argparse
import os
from pathlib import Path
import subprocess
import sys

from start_docker import LaunchError, wait_ready

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--base-url', default='http://127.0.0.1:8080')
parser.add_argument('--env-file', type=Path, default=Path(__file__).resolve().parents[1] / '.env')
parser.add_argument('--desk-load-seconds', type=int, default=0, help="Local demo only. Set to 5 through 7200 seconds.")
parser.add_argument('--wait', type=int, default=30)
args = parser.parse_args()
env = os.environ.copy()
if args.env_file.exists():
    for line in args.env_file.read_text().splitlines():
        if line.strip() and not line.lstrip().startswith('#') and '=' in line:
            key, value = line.split('=', 1)
            env[key.strip()] = value.strip()
env['VET_TEST_BASE_URL'] = args.base_url.rstrip('/')
try:
    wait_ready(env['VET_TEST_BASE_URL'], args.wait, require_web=False)
except LaunchError as error:
    sys.exit(str(error))
root = Path(__file__).resolve().parents[1]
ci_stack = env.get('GITHUB_ACTIONS') == 'true' and args.base_url.rstrip('/') == 'http://127.0.0.1:8080'
if ci_stack:
    env['VET_COMPOSE_CHECK'] = '1'
subprocess.run([sys.executable, str(root / 'tests' / 'api_integration.py')], env=env, cwd=root, check=True)
if args.desk_load_seconds:
    if args.base_url.rstrip('/') != 'http://127.0.0.1:8080':
        sys.exit('Run the desk sampler only on the disposable default demo.')
    subprocess.run([sys.executable, str(root / 'tests' / 'desk_load.py'), '--seconds',
                    str(args.desk_load_seconds)], env=env, cwd=root, check=True)
if ci_stack:
    subprocess.run([sys.executable, str(root / 'tests' / 'verify_stack.py')], env=env, cwd=root, check=True)

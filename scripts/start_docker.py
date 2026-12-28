#!/usr/bin/env python3
"""Build, start and check the local veterinary demo using Docker Compose."""
from __future__ import annotations

import argparse
from dataclasses import dataclass, field
import http.client
import http.cookiejar
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
REQUEST_ERRORS = (urllib.error.URLError, http.client.HTTPException, OSError, ValueError)


class LaunchError(Exception):
    """A safe, actionable error that does not include captured command output."""


@dataclass(frozen=True)
class DemoSettings:
    base_url: str
    password: str = field(repr=False)


def command(args: list[str], failure: str, *, timeout: int | None = 20) -> str:
    try:
        result = subprocess.run(args, cwd=ROOT, capture_output=True, text=True,
                                encoding='utf-8', errors='replace', timeout=timeout)
    except subprocess.TimeoutExpired:
        raise LaunchError(f'{failure} The command timed out.') from None
    except OSError:
        raise LaunchError(failure) from None
    if result.returncode:
        # Compose can include interpolated secrets in diagnostics. Never echo them.
        raise LaunchError(f'{failure} Exit code: {result.returncode}.')
    return result.stdout


def preflight() -> None:
    if not shutil.which('docker'):
        raise LaunchError('Docker CLI was not found. Install and start Docker Desktop '
                          '(Windows/macOS), or Docker Engine with the Compose plugin (Linux), then rerun.')
    version = command(['docker', 'compose', 'version', '--short'],
                      'Docker Compose is unavailable. Install the current Docker Compose plugin.')
    match = re.match(r'v?(\d+)\.', version.strip())
    if not match or int(match.group(1)) < 2:
        raise LaunchError('Docker Compose v2 or later is required; the legacy docker-compose v1 is unsupported.')
    platform = command(['docker', 'info', '--format', '{{.OSType}}'],
                       'Cannot reach the Docker engine. Start Docker Desktop or your Docker service '
                       'and check the current Docker context and access permissions.')
    if platform.strip() != 'linux':
        raise LaunchError('This stack requires Linux containers. Select a Linux Docker engine, then rerun.')


def configure() -> DemoSettings:
    if not (ROOT / '.env').exists():
        command([sys.executable, str(ROOT / 'scripts' / 'configure_demo.py'), '--quiet'],
                'Could not create local demo configuration. Check project-folder write access.')
    raw = command(['docker', 'compose', 'config', '--format', 'json'],
                  'Compose configuration is invalid. Check the required settings in .env.')
    try:
        services = json.loads(raw)['services']
        api = services['api']['environment']
        password = services['migrate']['environment']['DEMO_PASSWORD']
        port = next(int(item['published']) for item in services['web']['ports']
                    if item.get('target') == 80 and item.get('host_ip') == '127.0.0.1')
    except (ValueError, KeyError, TypeError, StopIteration):
        raise LaunchError('Expected local Compose services and a localhost web port were not found.') from None
    if str(api.get('DEMO_MODE')).lower() != 'true' or str(api.get('COOKIE_SECURE')).lower() != 'false':
        raise LaunchError('This launcher checks the local HTTP demo (DEMO_MODE=true, COOKIE_SECURE=false). '
                          'Use your deployment startup procedure for other configurations.')
    if not isinstance(password, str) or len(password) < 12 or not 1 <= port <= 65535:
        raise LaunchError('Check DEMO_PASSWORD (at least 12 characters) and WEB_PORT (1–65535) in .env.')
    return DemoSettings(f'http://127.0.0.1:{port}', password)


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def client():
    return urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect(),
                                      urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))


def request(opener, base: str, path: str, *, body=None, csrf: str | None = None,
            timeout: float = 5):
    headers = {'Accept': 'application/json', 'Origin': base}
    if body is not None:
        headers['Content-Type'] = 'application/json'
    if csrf:
        headers['X-CSRF-Token'] = csrf
    data = json.dumps(body).encode('utf-8') if body is not None else None
    with opener.open(urllib.request.Request(base + path, data=data, headers=headers), timeout=timeout) as response:
        return json.load(response)


def wait_ready(base: str, seconds: float, *, require_web: bool = True) -> None:
    opener = client()
    deadline = time.monotonic() + seconds
    while (remaining := deadline - time.monotonic()) > 0:
        try:
            ready = request(opener, base, '/api/ready', timeout=min(3, remaining))
            if isinstance(ready, dict) and ready.get('status') == 'ready':
                if not require_web:
                    return
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    break
                with opener.open(base + '/', timeout=min(3, remaining)) as response:
                    if response.status == 200 and 'text/html' in response.headers.get('Content-Type', ''):
                        return
        except REQUEST_ERRORS:
            pass
        time.sleep(min(1, max(0, deadline - time.monotonic())))
    target = 'web app' if require_web else 'API'
    raise LaunchError(f'The {target} did not become ready before the deadline. Check '
                      '`docker compose ps -a` and `docker compose logs --tail=80 database migrate api web`. '
                      'Use --wait to allow more startup time.')


def smoke(settings: DemoSettings) -> int:
    opener = client()
    session = None
    try:
        session = request(opener, settings.base_url, '/api/auth/login', body={
            'tenantCode': 'demo', 'email': 'doctor@demo.vet', 'password': settings.password})
        if not isinstance(session, dict) or not session.get('csrfToken'):
            raise LaunchError('Login returned an unexpected response; check the API version and logs.')
        board = request(opener, settings.base_url, '/api/whiteboard')
        if not isinstance(board, dict) or not isinstance(board.get('patients'), list):
            raise LaunchError('The authenticated whiteboard returned an unexpected response.')
        total = board.get('total')
        if type(total) is not int or total < len(board['patients']):
            raise LaunchError('The whiteboard patient count was invalid.')
        desk = request(opener, settings.base_url, '/api/work')
        if not isinstance(desk, dict) or not isinstance(desk.get('forms'), dict) or not {
                'shift', 'slots', 'queue', 'encounter', 'prescription'
        }.issubset(desk['forms']):
            raise LaunchError('The operations API is out of date. Check the API build and migrations.')
        return total
    except urllib.error.HTTPError as error:
        if error.code in (401, 403):
            raise LaunchError('Demo sign-in or session verification failed. Check DEMO_PASSWORD '
                              'against the existing database and the nginx Origin/cookie configuration. '
                              'Regenerating .env does not rotate existing account passwords.') from None
        raise LaunchError(f'Application smoke check failed with HTTP {error.code}; inspect API logs.') from None
    except REQUEST_ERRORS:
        raise LaunchError('Could not complete the authenticated whiteboard check; inspect API and web logs.') from None
    finally:
        if isinstance(session, dict) and session.get('csrfToken'):
            try:
                request(opener, settings.base_url, '/api/auth/logout', body={}, csrf=session['csrfToken'])
            except REQUEST_ERRORS:
                pass


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, epilog=
        'Requires Python 3.10+, a local Linux Docker engine and Docker Compose v2 or later. '
        'Existing configuration and database volumes are preserved. Passwords are not displayed.')
    parser.add_argument('--wait', type=int, default=120, metavar='SECONDS',
                        help='Readiness deadline after the build completes (default: 120).')
    parser.add_argument('--verify', action='store_true',
                        help='Also run API integration tests; they add fictional records to the demo database.')
    args = parser.parse_args(argv)
    if args.wait <= 0:
        parser.error('--wait must be greater than zero')
    try:
        print('Checking Docker and Compose...', flush=True)
        preflight()
        settings = configure()
        print('Building and starting containers; the first build can take several minutes...', flush=True)
        command(['docker', 'compose', 'up', '--build', '-d'],
                'Docker build/start failed. Inspect `docker compose ps -a`, or run '
                '`docker compose up --build -d` from the project folder for detailed diagnostics.', timeout=None)
        print('Waiting for the web app, then checking sign-in and the inpatient whiteboard...', flush=True)
        wait_ready(settings.base_url, args.wait)
        count = smoke(settings)
        print(f'Ready: {settings.base_url}\nClinic: demo\nAccount: doctor@demo.vet\n'
              f'Password: DEMO_PASSWORD in {ROOT / ".env"} (or your environment override)\n'
              f'Operations and whiteboard checks passed: {count} active inpatient(s).', flush=True)
        if args.verify:
            print('Running API integration tests; this adds fictional demo records...', flush=True)
            env = os.environ.copy()
            env['DEMO_PASSWORD'] = settings.password
            # Use the resolved Compose password, including any shell override.
            return subprocess.call([sys.executable, str(ROOT / 'scripts' / 'run_api_tests.py'),
                                    '--base-url', settings.base_url, '--env-file', os.devnull], cwd=ROOT, env=env)
        return 0
    except LaunchError as error:
        print(f'Error: {error}', file=sys.stderr)
        return 1
    except OSError:
        print('Error: A local file or command could not be accessed. Check project-folder permissions.', file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print('\nStopped. Check `docker compose ps -a` for containers that may already be running.', file=sys.stderr)
        return 130


if __name__ == '__main__':
    raise SystemExit(main())

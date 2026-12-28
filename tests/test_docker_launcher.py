#!/usr/bin/env python3
"""Local launcher checks; these do not build or run Docker containers."""
import contextlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch
import urllib.error

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from scripts import start_docker as launcher


class LauncherTests(unittest.TestCase):
    def test_missing_docker_stops_before_creating_configuration(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(launcher, 'ROOT', Path(folder)), \
                patch.object(launcher.shutil, 'which', return_value=None), \
                patch.object(launcher.subprocess, 'run') as run, \
                contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()) as errors:
            self.assertEqual(launcher.main([]), 1)
            self.assertIn('Docker CLI was not found', errors.getvalue())
            self.assertFalse((Path(folder) / '.env').exists())
            run.assert_not_called()

    def test_unreachable_engine_does_not_echo_sensitive_diagnostics(self):
        secret = 'fixture-secret-never-display'
        results = [subprocess.CompletedProcess([], 0, 'v5.8.1\n', ''),
                   subprocess.CompletedProcess([], 1, secret, secret)]
        with patch.object(launcher.shutil, 'which', return_value='/fixture/docker'), \
                patch.object(launcher.subprocess, 'run', side_effect=results), \
                contextlib.redirect_stdout(io.StringIO()) as output, \
                contextlib.redirect_stderr(io.StringIO()) as errors:
            self.assertEqual(launcher.main([]), 1)
            self.assertIn('Cannot reach the Docker engine', errors.getvalue())
            self.assertNotIn(secret, output.getvalue() + errors.getvalue())

    def test_modern_compose_is_accepted_and_v1_is_rejected(self):
        with patch.object(launcher.shutil, 'which', return_value='/fixture/docker'), \
                patch.object(launcher, 'command', side_effect=['5.8.1\n', 'linux\n']):
            launcher.preflight()
        with patch.object(launcher.shutil, 'which', return_value='/fixture/docker'), \
                patch.object(launcher, 'command', return_value='1.29.2\n'):
            with self.assertRaisesRegex(launcher.LaunchError, 'v2 or later'):
                launcher.preflight()

    def test_existing_configuration_is_preserved_and_resolved_values_are_used(self):
        settings = {'services': {
            'api': {'environment': {'DEMO_MODE': 'true', 'COOKIE_SECURE': 'false'}},
            'migrate': {'environment': {'DEMO_PASSWORD': 'fixture-shell-override'}},
            'web': {'ports': [{'target': 80, 'published': '8091', 'host_ip': '127.0.0.1'}]}}}
        with tempfile.TemporaryDirectory() as folder, patch.object(launcher, 'ROOT', Path(folder)), \
                patch.object(launcher, 'command', return_value=json.dumps(settings)) as command:
            existing = Path(folder) / '.env'
            existing.write_text('DEMO_PASSWORD=fixture-existing-value\n')
            resolved = launcher.configure()
            self.assertEqual(resolved.base_url, 'http://127.0.0.1:8091')
            self.assertEqual(resolved.password, 'fixture-shell-override')
            self.assertNotIn(resolved.password, repr(resolved))
            self.assertEqual(existing.read_text(), 'DEMO_PASSWORD=fixture-existing-value\n')
            command.assert_called_once()

    def test_readiness_stops_at_deadline(self):
        with patch.object(launcher, 'request', side_effect=urllib.error.URLError('fixture unavailable')):
            with self.assertRaisesRegex(launcher.LaunchError, 'before the deadline'):
                launcher.wait_ready('http://127.0.0.1:1', 0.01)

    def test_api_only_retries_startup_reset_and_unready_database(self):
        base = 'http://127.0.0.1:8080'
        replies = [ConnectionResetError(104, 'Connection reset by peer'),
                   urllib.error.HTTPError(base, 503, 'Starting', {}, None),
                   {'status': 'starting'}, {'status': 'ready'}]
        with patch.object(launcher, 'request', side_effect=replies) as request, \
                patch.object(launcher.time, 'sleep') as sleep:
            launcher.wait_ready(base, 180, require_web=False)
        self.assertEqual([call.args[2] for call in request.call_args_list], ['/api/ready'] * 4)
        self.assertEqual(sleep.call_count, 3)

    def test_repeated_connection_reset_stops_at_api_deadline(self):
        with patch.object(launcher, 'request', side_effect=ConnectionResetError('unavailable')):
            with self.assertRaisesRegex(launcher.LaunchError, 'API.*before the deadline'):
                launcher.wait_ready('http://127.0.0.1:1', 0.02, require_web=False)

    def test_http_readiness_origin_cookie_whiteboard_and_logout(self):
        seen = []

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def reply(self, status, body, content_type='application/json', cookie=None):
                data = body.encode() if isinstance(body, str) else json.dumps(body).encode()
                self.send_response(status)
                self.send_header('Content-Type', content_type)
                self.send_header('Content-Length', str(len(data)))
                if cookie:
                    self.send_header('Set-Cookie', cookie)
                self.end_headers()
                self.wfile.write(data)

            def do_GET(self):
                if self.path == '/api/ready':
                    self.reply(200, {'status': 'ready'})
                elif self.path == '/':
                    self.reply(200, '<html>fixture app</html>', 'text/html')
                elif self.path == '/api/work' and self.headers.get('Cookie') == 'vet_session=fixture':
                    seen.append('operations')
                    self.reply(200, {'forms': dict.fromkeys(['shift', 'slots', 'queue', 'encounter', 'prescription'])})
                elif self.path == '/api/whiteboard' and self.headers.get('Cookie') == 'vet_session=fixture':
                    seen.append('authenticated board')
                    self.reply(200, {'patients': [{'id': 'fixture'}], 'total': 1})
                else:
                    self.reply(401, {})

            def do_POST(self):
                if self.headers.get('Origin') != base:
                    return self.reply(403, {})
                body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                if self.path == '/api/auth/login' and body == {
                        'tenantCode': 'demo', 'email': 'doctor@demo.vet', 'password': 'fixture-password'}:
                    seen.append('origin login')
                    self.reply(200, {'csrfToken': 'fixture-csrf'}, cookie='vet_session=fixture; Path=/api; HttpOnly')
                elif self.path == '/api/auth/logout' and self.headers.get('X-CSRF-Token') == 'fixture-csrf':
                    seen.append('logout')
                    self.reply(200, {})
                else:
                    self.reply(401, {})

        server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        base = f'http://127.0.0.1:{server.server_port}'
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            launcher.wait_ready(base, 2)
            self.assertEqual(launcher.smoke(launcher.DemoSettings(base, 'fixture-password')), 1)
            self.assertEqual(seen, ['origin login', 'authenticated board', 'operations', 'logout'])
        finally:
            server.shutdown()
            server.server_close()
            thread.join()


if __name__ == '__main__':
    unittest.main(verbosity=2)

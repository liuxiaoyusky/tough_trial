"""Minimal App Store Connect client for this app's local release scripts."""
import base64
import json
from pathlib import Path
import subprocess
import time
import urllib.request

CONFIG = Path.home() / '.config/tough-trial/release/config.json'
APP_ID = '6817721911'
BUNDLE_ID = 'com.skyliu.toughtrial'


def private_file(path):
    path = Path(path).expanduser()
    if path.stat().st_mode & 0o077:
        raise ValueError(f'File must be private to its owner: {path.name}')
    return path


def configuration():
    config = json.loads(private_file(CONFIG).read_text())
    if config['app_id'] != APP_ID or config['bundle_id'] != BUNDLE_ID:
        raise ValueError('Release configuration belongs to another app')
    private_file(config['key_path'])
    return config


def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b'=')


def jwt(config):
    now = int(time.time())
    message = b'.'.join(b64(json.dumps(item, separators=(',', ':')).encode()) for item in [
        {'alg': 'ES256', 'kid': config['key_id'], 'typ': 'JWT'},
        {'iss': config['issuer_id'], 'iat': now, 'exp': now + 600, 'aud': 'appstoreconnect-v1'}])
    result = subprocess.run(['/usr/bin/openssl', 'dgst', '-sha256', '-sign', config['key_path']],
                            input=message, capture_output=True, timeout=10)
    if result.returncode:
        raise ValueError('API key could not sign a request')
    der = result.stdout
    if len(der) < 8 or der[0] != 48 or der[2] != 2:
        raise ValueError('Invalid ES256 signature')
    length = der[3]
    r = der[4:4 + length]
    offset = 4 + length
    if offset + 2 > len(der) or der[offset] != 2:
        raise ValueError('Invalid ES256 signature')
    s = der[offset + 2:offset + 2 + der[offset + 1]]
    raw = int.from_bytes(r, 'big').to_bytes(32, 'big') + int.from_bytes(s, 'big').to_bytes(32, 'big')
    return (message + b'.' + b64(raw)).decode()


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None  # Never forward an authenticated request to another host.


def request(path, *, data=None):
    if not path.startswith('/v1/') or any(c in path for c in ('\r', '\n', '#')):
        raise ValueError('Expected an App Store Connect v1 path')
    config = configuration()
    headers = {'Authorization': 'Bearer ' + jwt(config)}
    body = None
    if data is not None:
        body = json.dumps(data).encode()
        headers['Content-Type'] = 'application/json'
    req = urllib.request.Request('https://api.appstoreconnect.apple.com' + path, data=body, headers=headers)
    with urllib.request.build_opener(NoRedirect).open(req, timeout=30) as response:
        return json.load(response)

#!/usr/bin/env python3
"""Reject local private settings in a proposed commit or distribution, without logging them."""
import argparse
import json
from pathlib import Path
import subprocess
from urllib.parse import urlsplit
import zipfile

parser = argparse.ArgumentParser()
parser.add_argument('--index', action='store_true')
parser.add_argument('--archive', type=Path)
args = parser.parse_args()
settings = Path.home() / 'Library/Application Support/NightWatch/private-settings.json'
needles = []
if settings.exists():
    url = json.loads(settings.read_text()).get('morningURL', '')
    parts = urlsplit(url)
    # Protect the full address, its host, and its private path even when assembled separately.
    needles = [s.encode() for s in [url, parts.hostname or '', parts.path.strip('/')] if len(s) >= 8]

signing_config = Path.home() / 'Library/Application Support/NightWatch/Signing/identity.json'
if signing_config.exists():
    password = json.loads(signing_config.read_text()).get('password', '')
    if len(password) >= 8: needles.append(password.encode())
needles += [b'-----BEGIN ' + kind + b'-----' for kind in [b'PRIVATE KEY', b'RSA PRIVATE KEY']]
problems = []
if args.archive:
    with zipfile.ZipFile(args.archive) as archive:
        blobs = [(item.filename, archive.read(item)) for item in archive.infolist() if not item.is_dir()]
else:
    command = ['git', 'ls-files', '--cached', '-z'] if args.index else ['git', 'ls-files', '--cached', '--others', '--exclude-standard', '-z']
    names = subprocess.check_output(command).decode().strip('\0').split('\0')
    blobs = []
    for name in filter(None, names):
        data = subprocess.check_output(['git', 'show', ':' + name]) if args.index else Path(name).read_bytes()
        blobs.append((name, data))
for name, data in blobs:
    if any(needle in data for needle in needles):
        problems.append(name)
    if Path(name).name in ['private-settings.json', 'usage.json', 'identity.json'] or Path(name).suffix in ['.keychain-db', '.p12', '.pfx']:
        problems.append(name)
if problems:
    print('FAIL: private material detected in ' + ', '.join(sorted(set(problems))))
    raise SystemExit(1)
print(f'PASS: {len(blobs)} files checked; private URL, state, and signing secrets are absent.')
if not needles:
    print('No local private URL configured; only private filenames were checked.')

#!/usr/bin/env python3
"""Explicit one-time user-domain trust for the NightWatch certificate, CODE SIGNING ONLY."""
import json
from pathlib import Path
import subprocess

folder = Path.home() / 'Library/Application Support/NightWatch/Signing'
config = json.loads((folder / 'identity.json').read_text())
certificate = folder / 'certificate.pem'
result = subprocess.run(['/usr/bin/security', 'find-certificate', '-c', 'NightWatch Local Code Signing', '-p', config['keychain']], capture_output=True, check=True)
certificate.write_bytes(result.stdout)
certificate.chmod(0o600)
# No -d (admin domain), no system keychain, no TLS/SSL policy. This trust is
# limited to the user's code-signing policy for this one local certificate.
subprocess.run(['/usr/bin/security', 'add-trusted-cert', '-r', 'trustRoot', '-p', 'codeSign', str(certificate)], check=True)
print('NightWatch local certificate trusted for user-domain code signing only.')

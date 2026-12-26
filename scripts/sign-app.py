#!/usr/bin/env python3
"""Sign with the same local identity, or an explicitly selected external identity."""
import json
import os
from pathlib import Path
import subprocess
import sys

if len(sys.argv) != 2:
    raise SystemExit('Usage: sign-app.py APP_PATH')
app = Path(sys.argv[1]).resolve()
identity = os.environ.get('NIGHTWATCH_SIGNING_IDENTITY')
config_path = Path.home() / 'Library/Application Support/NightWatch/Signing/identity.json'
args = ['/usr/bin/codesign', '--force', '--timestamp=none', '--identifier', 'local.nightwatch.app']
if identity:
    args += ['--sign', identity]
elif config_path.exists():
    config = json.loads(config_path.read_text())
    unlock = subprocess.run(['/usr/bin/security', 'unlock-keychain', '-p', config['password'], config['keychain']], capture_output=True)
    if unlock.returncode:
        raise SystemExit('Cannot unlock the local NightWatch signing keychain.')
    args += ['--keychain', config['keychain'], '--sign', config['identity']]
else:
    raise SystemExit('No persistent signing identity configured. Run scripts/setup-signing.py once, or set NIGHTWATCH_SIGNING_IDENTITY. Ad hoc fallback is disabled.')
result = subprocess.run(args + [str(app)], capture_output=True)
if result.returncode:
    # codesign output contains no private key or password.
    sys.stderr.buffer.write(result.stderr)
    raise SystemExit(result.returncode)
check = subprocess.run(['/usr/bin/codesign', '--display', '--requirements', '-', str(app)], capture_output=True, text=True)
if check.returncode or 'cdhash ' in check.stderr + check.stdout:
    raise SystemExit('The signature is version-bound rather than certificate-bound; refusing the build.')
verified = subprocess.run(['/usr/bin/codesign', '--verify', '--deep', '--strict', str(app)], capture_output=True)
if verified.returncode:
    sys.stderr.buffer.write(verified.stderr)
    raise SystemExit('Code-signing verification failed. The one-time local code-signing trust step may be required.')
print('Signed with the persistent NightWatch identity.')

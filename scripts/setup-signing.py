#!/usr/bin/env python3
"""Create a private, reusable code-signing identity for this Mac. Never install a trust root."""
import datetime
import hashlib
import json
import os
from pathlib import Path
import secrets
import subprocess
import tempfile

folder = Path.home() / 'Library/Application Support/NightWatch/Signing'
config_path = folder / 'identity.json'
folder.mkdir(parents=True, exist_ok=True, mode=0o700)
os.chmod(folder, 0o700)
if config_path.exists():
    print('A local NightWatch signing identity is already configured; keeping it.')
    raise SystemExit(0)

keychain = folder / 'NightWatch.keychain-db'
if keychain.exists():
    raise SystemExit('An incomplete signing setup exists. Inspect the local Signing folder before retrying.')
password = secrets.token_urlsafe(32)

def run(*args):
    result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if result.returncode:
        # Arguments can contain a keychain password. Do not echo them or tool output.
        raise RuntimeError('Signing setup step failed: ' + Path(args[0]).name + ' ' + args[1] + ': ' + result.stderr.decode(errors='replace').replace(password, '<redacted>'))
    return result.stdout

# No Apple account, login password, global trust settings, or system keychain is used.
with tempfile.TemporaryDirectory(prefix='.setup-', dir=folder) as tmp:
    tmp = Path(tmp)
    os.chmod(tmp, 0o700)
    ext = tmp / 'certificate.cnf'
    ext.write_text('''[req]
prompt = no
distinguished_name = subject
x509_extensions = extensions
[subject]
CN = NightWatch Local Code Signing
O = NightWatch Local
[extensions]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
''')
    key, cert, p12 = tmp / 'key.pem', tmp / 'certificate.pem', tmp / 'identity.p12'
    old_umask = os.umask(0o077)
    keychain_created = False
    try:
        run('/usr/bin/openssl', 'req', '-new', '-x509', '-newkey', 'rsa:3072', '-sha256', '-days', '3650', '-nodes',
            '-config', str(ext), '-keyout', str(key), '-out', str(cert))
        # The transport bundle is temporary, owner-only, and removed after import.
        run('/usr/bin/openssl', 'pkcs12', '-export', '-inkey', str(key), '-in', str(cert),
            '-name', 'NightWatch Local Code Signing', '-out', str(p12), '-passout', 'pass:' + password,
            '-macalg', 'sha1', '-keypbe', 'PBE-SHA1-3DES', '-certpbe', 'PBE-SHA1-3DES')
        certificate_der = run('/usr/bin/openssl', 'x509', '-in', str(cert), '-outform', 'DER')
        fingerprint = hashlib.sha1(certificate_der).hexdigest().upper()
        run('/usr/bin/security', 'create-keychain', '-p', password, str(keychain))
        keychain_created = True
        run('/usr/bin/security', 'unlock-keychain', '-p', password, str(keychain))
        run('/usr/bin/security', 'set-keychain-settings', '-lut', '3600', str(keychain))
        run('/usr/bin/security', 'import', str(p12), '-k', str(keychain), '-P', password, '-T', '/usr/bin/codesign')
        run('/usr/bin/security', 'set-key-partition-list', '-S', 'apple-tool:,apple:', '-s', '-k', password, str(keychain))
        config = {'keychain': str(keychain), 'password': password, 'identity': fingerprint,
                  'createdAt': datetime.datetime.now(datetime.timezone.utc).isoformat()}
        temporary_config = folder / '.identity.json.tmp'
        temporary_config.write_text(json.dumps(config))
        os.chmod(temporary_config, 0o600)
        os.replace(temporary_config, config_path)
    except Exception:
        if keychain_created:
            subprocess.run(['/usr/bin/security', 'delete-keychain', str(keychain)], capture_output=True)
        raise
    finally:
        os.umask(old_umask)
print('Private NightWatch signing identity created outside the repository. No trust root was installed.')

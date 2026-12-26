#!/usr/bin/env python3
"""Verify that an actual update keeps its identity; never weaken the requirement."""
import hashlib
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
with tempfile.TemporaryDirectory(prefix='signing-check-', dir=root / '.build') as folder:
    folder = Path(folder)
    apps = [folder / 'First.app', folder / 'Updated.app']
    for app in apps:
        shutil.copytree(root / 'dist/NightWatch.app', app)
    info_path = apps[1] / 'Contents/Info.plist'
    info = plistlib.loads(info_path.read_bytes())
    info['CFBundleVersion'] += '-signature-compatibility-check'
    info_path.write_bytes(plistlib.dumps(info))
    # Use a different executable as well as different bundle metadata.
    debug = root / '.build/out/Products/Debug/NightWatch'
    if debug.exists(): shutil.copy2(debug, apps[1] / 'Contents/MacOS/NightWatch')
    requirements = []
    for app in apps:
        subprocess.run(['python3', str(root / 'scripts/sign-app.py'), str(app)], check=True)
        result = subprocess.run(['/usr/bin/codesign', '-d', '-r-', str(app)], capture_output=True, text=True, check=True)
        line = next(line for line in (result.stdout + result.stderr).splitlines() if 'designated =>' in line)
        requirements.append(line.split('designated =>', 1)[1].strip())
    assert requirements[0] == requirements[1] and 'cdhash ' not in requirements[0]
    for app in apps:
        subprocess.run(['/usr/bin/codesign', '--verify', '--strict', '-R', '=' + requirements[0], str(app)], check=True)
    wrong = 'identifier "local.nightwatch.app" and certificate root = H"' + '0' * 40 + '"'
    rejected = subprocess.run(['/usr/bin/codesign', '--verify', '-R', '=' + wrong, str(apps[0])], capture_output=True)
    assert rejected.returncode != 0
print('PASS: changed builds share the same certificate-bound identity; an unrelated signer is rejected.')

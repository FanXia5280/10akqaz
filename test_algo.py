"""Compatibility entry point: test the production JavaScript, not a Python copy.
Run: python test_algo.py (requires Node.js).
"""
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parent
candidates = [
    shutil.which('node'),
    Path(sys.executable).resolve().parent.parent / 'node' / 'bin' / 'node.exe',
    Path.home() / '.dsh' / 'dsh-runtimes' / 'dsh-primary-runtime' / 'dependencies' / 'node' / 'bin' / 'node.exe',
]
node = next((Path(candidate) for candidate in candidates if candidate and Path(candidate).is_file()), None)
if node is None:
    raise SystemExit('Node.js is required. Install Node.js, then run: node tests/mahjong.test.js')
# Inherit stdio, which also works in confined Windows sessions.
raise SystemExit(subprocess.run([str(node), str(ROOT / 'tests' / 'mahjong.test.js')], cwd=ROOT).returncode)

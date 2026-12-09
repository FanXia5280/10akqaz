"""Parse project metadata and syntax-check CI shell/Python without executing it."""
from pathlib import Path
import ast
import json
import plistlib
import re
import shutil
import subprocess
import xml.etree.ElementTree as ET
import yaml

root = Path(__file__).resolve().parents[1]
workflow_path = root / '.github/workflows/ios.yml'
workflow = yaml.load(workflow_path.read_text(encoding='utf-8'), Loader=yaml.BaseLoader)
assert 'workflow_dispatch' in workflow['on']
assert set(workflow['jobs']) == {'build', 'release'}
assert workflow['jobs']['build']['runs-on'].startswith('macos-')
assert workflow['jobs']['release']['needs'] == 'build'
assert workflow['jobs']['release']['permissions']['contents'] == 'write'
project = yaml.safe_load((root / 'ios/project.yml').read_text(encoding='utf-8'))
assert project['targets']['GlassDrop']['platform'] == 'iOS'
assert str(project['options']['deploymentTarget']['iOS']) == '26.0'
info = plistlib.loads((root / 'ios/GlassDrop/Info.plist').read_bytes())
assert info['GLASSDROP_GITHUB_OWNER'] == '$(GLASSDROP_GITHUB_OWNER)'
assert info['GLASSDROP_GITHUB_REPO'] == '$(GLASSDROP_GITHUB_REPO)'
assert info['NSLocalNetworkUsageDescription']
ET.parse(root / 'windows/assets/GlassDrop.manifest')
for contents in (root / 'ios/GlassDrop/Resources').rglob('Contents.json'):
    json.loads(contents.read_text(encoding='utf-8'))
print('PASS: workflow YAML, XcodeGen YAML, app plist, Windows manifest and asset catalogs')
bash = shutil.which('bash') or r'C:\Program Files\Git\bin\bash.exe'
if not Path(bash).is_file():
    raise SystemExit('Git Bash is required to syntax-check embedded CI shell scripts.')
output = root / 'windows/build/ci-validation'
output.mkdir(parents=True, exist_ok=True)
count = 0
python_count = 0
for job_name, job in workflow['jobs'].items():
    for index, step in enumerate(job.get('steps', [])):
        if 'run' not in step:
            continue
        file = output / f'{job_name}-{index}.sh'
        file.write_text(step['run'], encoding='utf-8', newline='\n')
        subprocess.run([bash, '-n', str(file)], check=True)
        count += 1
        for block in re.findall(r"python3\b[^\n]*<<'PY'\n(.*?)\nPY(?:\n|$)", step['run'], re.S):
            ast.parse(block, filename=f'{job_name}-{index}-embedded.py')
            python_count += 1
assert python_count == 5, 'Expected Xcode selection, archive metadata, release index, compiler annotations and Simulator selection Python checks'
print(f'PASS: bash -n on all {count} embedded CI scripts')
print(f'PASS: Python syntax for all {python_count} embedded CI checks')
print('iOS Swift compilation still requires Xcode 26 on macOS / GitHub Actions.')

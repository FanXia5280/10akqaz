"""Export named XCUITest screenshot attachments for release review."""
from pathlib import Path
import json
import shutil
import sys

folder = Path(sys.argv[1])
output = Path(sys.argv[2])
manifest = json.loads((folder / 'manifest.json').read_text(encoding='utf-8'))


def dictionaries(value):
    if isinstance(value, dict):
        yield value
        for child in value.values():
            yield from dictionaries(child)
    elif isinstance(value, list):
        for child in value:
            yield from dictionaries(child)


names = ['GlassDrop-iPhone-transfer', 'GlassDrop-iPhone-update', 'GlassDrop-iPhone-update-share']
for name in names:
    matches = []
    for node in dictionaries(manifest):
        strings = [value for value in node.values() if isinstance(value, str)]
        if not any(value == name or value.startswith(name + '.') for value in strings):
            continue
        for value in strings:
            path = folder / Path(value).name
            if path.suffix.lower() == '.png' and path.is_file():
                matches.append(path)
    if not matches:
        matches = [path for path in folder.rglob('*.png') if path.stem == name or path.name.startswith(name + '.')]
    if not matches:
        print(json.dumps(manifest, ensure_ascii=False, indent=2)[:12000])
        raise SystemExit(f'No exported screenshot attachment named {name}')
    target = output / (name + '.png')
    shutil.copy2(matches[0], target)
    print('PASS: actual Simulator screenshot:', target)

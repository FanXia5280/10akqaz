"""Validate configuration, WXML structure and bundled tile resources.
Run with the bundled Python that includes Pillow and lxml.
"""
from pathlib import Path
import json
import re
from PIL import Image
from lxml import etree

ROOT = Path(__file__).resolve().parents[1]
json_files = [ROOT / name for name in ('app.json', 'project.config.json', 'project.private.config.json', 'sitemap.json')]
json_files += list((ROOT/'pages').rglob('*.json')) + list((ROOT/'components').rglob('*.json'))
for file in json_files:
    json.loads(file.read_text(encoding='utf-8'))

wxml_files = list((ROOT/'pages').rglob('*.wxml')) + list((ROOT/'components').rglob('*.wxml'))
for file in wxml_files:
    source = file.read_text(encoding='utf-8')
    # 检查 {{}} 表达式内圆括号/方括号是否平衡（忽略字符串字面量），
    # 提前捕获类似 index.wxml 第136行曾出现的少写一个右括号的编译错误。
    for match in re.finditer(r'\{\{(.*?)\}\}', source, flags=re.S):
        expr = match.group(1)
        stripped = re.sub(r"'(?:[^'\\]|\\.)*'", '', expr)
        stripped = re.sub(r'"(?:[^"\\]|\\.)*"', '', stripped)
        for open_ch, close_ch in (('(', ')'), ('[', ']')):
            if stripped.count(open_ch) != stripped.count(close_ch):
                raise SystemExit(f'{file}: unbalanced {open_ch}{close_ch} in expression: {expr}')
    # WXML allows bare wx:else, JS && in expressions and relational `<` in
    # expressions, unlike strict XML. Escape ampersands and non-tag `<` tokens.
    normalized = re.sub(r'\bwx:else(?=\s|>)', 'wx:else=""', source)
    normalized = normalized.replace('&', '&amp;')
    normalized = re.sub(r'<(?!/?[A-Za-z][A-Za-z0-9:_-]*(?=[\s/>])|!--|!DOCTYPE|\?)', '&lt;', normalized)
    etree.fromstring(('<root xmlns:wx="urn:wx">' + normalized + '</root>').encode('utf-8'))

images = []
for code in range(34):
    file = ROOT/'assets'/'tiles'/f'{code}.png'
    with Image.open(file) as image:
        assert image.size == (180,240), (file, image.size)
        assert image.mode == 'RGBA', (file, image.mode)
        image.verify()
    images.append(file)
share_cover = ROOT/'assets'/'share-cover.png'
with Image.open(share_cover) as image:
    assert image.size == (500,400), (share_cover, image.size)
    image.verify()
timeline_cover = ROOT/'assets'/'share-cover-timeline.png'
with Image.open(timeline_cover) as image:
    assert image.size == (500,500), (timeline_cover, image.size)
    image.verify()
page = (ROOT/'pages'/'index'/'index.js').read_text(encoding='utf-8')
wxml = (ROOT/'pages'/'index'/'index.wxml').read_text(encoding='utf-8')
handlers = set(re.findall(r'bindtap="([A-Za-z_][A-Za-z0-9_]*)"', wxml))
for handler in handlers:
    assert re.search(r'\b' + re.escape(handler) + r'\s*\(', page), handler
assert 'open-type="share"' in wxml, 'missing native share button'
for handler in ('onShareAppMessage', 'onShareTimeline'):
    assert re.search(r'\b' + handler + r'\s*\(', page), handler
page_json = json.loads((ROOT/'pages'/'index'/'index.json').read_text(encoding='utf-8'))
assert page_json['usingComponents']['mahjong-tile'] == '/components/mahjong-tile/index'
assert json.loads((ROOT/'components'/'mahjong-tile'/'index.json').read_text(encoding='utf-8'))['component'] is True
print(f'PASS: {len(json_files)} JSON configs, {len(wxml_files)} WXML structures, {len(images)} tile PNGs, 2 share cover PNGs, {len(handlers)} page event bindings and sharing hooks.')

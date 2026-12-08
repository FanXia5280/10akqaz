from pathlib import Path
from PIL import Image

root = Path(__file__).resolve().parents[1]
source = root / 'ios/GlassDrop/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png'
image = Image.open(source).convert('RGBA')
target = root / 'windows/assets/GlassDrop.ico'
image.save(target, format='ICO', sizes=[(16,16),(24,24),(32,32),(48,48),(64,64),(128,128),(256,256)])
print(target)

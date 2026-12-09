"""公共构建只接受与产品版本一致的空音源清单。"""

import json
from pathlib import Path
import sys


sys.stdout.reconfigure(encoding='utf-8')
sys.stderr.reconfigure(encoding='utf-8')
root = Path(__file__).resolve().parents[1]
version = json.loads((root / 'lukmusic-version.json').read_text(encoding='utf-8'))
assets = root / 'assets/bundled-sources'
manifest = json.loads((assets / 'manifest.json').read_text(encoding='utf-8'))
expected = {'schemaVersion': 1, 'productVersion': version['version'], 'productBuild': version['build'], 'sources': []}
if manifest != expected:
    raise SystemExit('公共构建必须使用当前产品版本的空包内音源清单')
if any(path.is_file() and path.name != 'manifest.json' for path in assets.rglob('*')):
    raise SystemExit('公共构建不得包含额外包内音源文件')
samples = root / 'assets/source-acceptance'
if samples.exists() and any(path.is_file() for path in samples.rglob('*')):
    raise SystemExit('公共构建不得包含本机音源验收样本')
print('公共音源输入检查通过：当前版本空清单，无私人脚本或验收样本。')

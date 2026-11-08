import hashlib
import json
import sys
from pathlib import Path

root, version = Path(sys.argv[1]), sys.argv[2]
metadata = json.loads((root / 'argon-release.json').read_text())
assert metadata['schema'] == 2 and metadata['version'] == version
assert metadata['application']['destination'] == 'argon.zip'
assert metadata['seed']['writeRoots'] == ['.tmp_update', 'boot', 'Roms', 'Bios']
for key, name in [('application', 'argon.zip'), ('seed', 'argon-seed.zip')]:
    assert metadata[key]['asset'] == name
    assert hashlib.sha256((root / name).read_bytes()).hexdigest() == metadata[key]['sha256']

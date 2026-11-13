import hashlib
import json
import sys
import zipfile
from pathlib import Path

root, version = Path(sys.argv[1]), sys.argv[2]
metadata = json.loads((root / 'argon-release.json').read_text())
assert metadata['schema'] == 2 and metadata['version'] == version
assert metadata['application']['destination'] == 'argon.zip'
assert metadata['seed']['writeRoots'] == ['.tmp_update', 'boot', 'System', 'Roms', 'Bios']
for key, name in [('application', 'argon.zip'), ('seed', 'argon-seed.zip')]:
    assert metadata[key]['asset'] == name
    assert hashlib.sha256((root / name).read_bytes()).hexdigest() == metadata[key]['sha256']
with zipfile.ZipFile(root / 'argon.zip') as application:
    manifest = application.read('manifest.toml').decode()
    assert 'format = 4\n' in manifest
    assert 'profiles = ["armv7-neon-gnueabihf-glibc217", "aarch64-gnu-glibc217"]\n' in manifest
    assert 'payload/.tmp_update/updater' not in application.namelist()
with zipfile.ZipFile(root / 'argon-seed.zip') as seed:
    assert '.tmp_update/updater' not in seed.namelist()
    assert 'System/starts/00-argon.sh' in seed.namelist()

"""Assemble an experimental SD overlay from verified ARM build artifacts."""
import argparse
import hashlib
import json
import pathlib
import zipfile

VERMAGIC = b'vermagic=4.9.84 SMP preempt mod_unload ARMv7 thumb2 p2v8 \0'
INPUTS = {
    'kernel_revision': '979122be45d470e959c2245c996fa93dea10069b',
    'kernel_sha256': '7c3a2f881c43c129557d8ccdcd9a8ca9b13039e32946d978cacdfdc8550bec33',
    'toolchain_sha256': '5b3f20e1327edc3073e545a5bd3d15f33e7f94181ff4e37a76e95924c1b439b9',
}

def arm_elf(data):
    return len(data) >= 52 and data[:6] == b'\x7fELF\x01\x01' and int.from_bytes(data[18:20], 'little') == 40

def assemble(module_dir, blocker, supervisor, helper, output):
    manifest = json.loads((module_dir / 'build-manifest.json').read_text())
    binary = (module_dir / 'argon-early.ko').read_bytes()
    if not arm_elf(binary):
        raise ValueError('artifacts must be little-endian ARM ELF32')
    if VERMAGIC not in binary:
        raise ValueError('module vermagic mismatch')
    if any(manifest.get(key) != value for key, value in INPUTS.items()):
        raise ValueError('unverified kernel or compiler inputs')
    if hashlib.sha256(binary).hexdigest() != manifest.get('module_sha256'):
        raise ValueError('module digest mismatch')
    if hashlib.sha256((module_dir / 'kernel.config').read_bytes()).hexdigest() != manifest.get('configuration_sha256'):
        raise ValueError('kernel configuration digest mismatch')
    payloads = {
        'boot/argon-early.ko': (binary, 0o644),
        '.tmp_update/runtime.sh': (blocker.read_bytes(), 0o755),
        '.tmp_update/updater': (blocker.read_bytes(), 0o755),
        '.tmp_update/argon-supervisor': (supervisor.read_bytes(), 0o755),
        '.tmp_update/argon-early-start': (helper.read_bytes(), 0o755),
    }
    package_manifest = dict(manifest, blocker_sha256=hashlib.sha256(payloads['.tmp_update/runtime.sh'][0]).hexdigest(),
                            supervisor_sha256=hashlib.sha256(payloads['.tmp_update/argon-supervisor'][0]).hexdigest(),
                            updater_sha256=hashlib.sha256(payloads['.tmp_update/updater'][0]).hexdigest(),
                            helper_sha256=hashlib.sha256(payloads['.tmp_update/argon-early-start'][0]).hexdigest(),
                            boot_mode='early-only')
    payloads['.tmp_update/argon-early-build-manifest.json'] = (
        (json.dumps(package_manifest, indent=2) + '\n').encode(), 0o644)
    output.parent.mkdir(parents=True, exist_ok=True)
    temporary = output.with_suffix('.zip.tmp')
    with zipfile.ZipFile(temporary, 'w', zipfile.ZIP_DEFLATED) as archive:
        for name, (data, mode) in payloads.items():
            info = zipfile.ZipInfo(name, (2026, 1, 1, 0, 0, 0))
            info.create_system = 3
            info.external_attr = (0o100000 | mode) << 16
            info.compress_type = zipfile.ZIP_DEFLATED
            archive.writestr(info, data)
    with zipfile.ZipFile(temporary) as archive:
        if archive.testzip() is not None or set(archive.namelist()) != set(payloads):
            raise ValueError('archive verification failed')
    temporary.replace(output)

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--module-dir', type=pathlib.Path, required=True)
    parser.add_argument('--blocker', type=pathlib.Path, required=True)
    parser.add_argument('--supervisor', type=pathlib.Path, required=True)
    parser.add_argument('--helper', type=pathlib.Path, required=True)
    parser.add_argument('--output', type=pathlib.Path, required=True)
    options = parser.parse_args()
    assemble(options.module_dir, options.blocker, options.supervisor, options.helper, options.output)
    print(options.output)

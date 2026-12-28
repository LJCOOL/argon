"""Validate experimental overlay safety before producing device files."""
import hashlib
import importlib.util
import json
import pathlib
import tempfile
import unittest
import zipfile

SCRIPT = pathlib.Path(__file__).with_name('make_early_boot_overlay.py')

class OverlayTests(unittest.TestCase):
    def setUp(self):
        spec = importlib.util.spec_from_file_location('overlay', SCRIPT)
        self.overlay = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.overlay)
        self.temp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.temp.name)
        self.module = self.root / 'module'
        self.module.mkdir()
        self.blocker = self.root / 'blocker'
        header = bytearray(52)
        header[:6] = b'\x7fELF\x01\x01'
        header[18:20] = (40).to_bytes(2, 'little')
        self.blocker.write_text('#!/bin/sh\nwhile :; do sleep 60; done\n')
        self.binary = self.module / 'argon-early.ko'
        self.binary.write_bytes(header + b'\0vermagic=4.9.84 SMP preempt mod_unload ARMv7 thumb2 p2v8 \0/mnt/SDCARD/boot/argon-early-start\0')
        (self.module / 'kernel.config').write_text('verified config\n')
        self.manifest = {
            'kernel_revision': '979122be45d470e959c2245c996fa93dea10069b',
            'kernel_sha256': '7c3a2f881c43c129557d8ccdcd9a8ca9b13039e32946d978cacdfdc8550bec33',
            'toolchain_sha256': '5b3f20e1327edc3073e545a5bd3d15f33e7f94181ff4e37a76e95924c1b439b9',
            'module_sha256': hashlib.sha256(self.binary.read_bytes()).hexdigest(),
            'configuration_sha256': hashlib.sha256((self.module / 'kernel.config').read_bytes()).hexdigest(),
        }
        self.write_manifest()
        self.supervisor = self.root / 'supervisor'
        self.helper = self.root / 'helper'
        self.supervisor.write_text('#!/bin/sh\nexit 0\n')
        self.helper.write_text('#!/bin/sh\nexit 0\n')
        self.output = self.root / 'overlay.zip'

    def tearDown(self):
        self.temp.cleanup()

    def write_manifest(self):
        (self.module / 'build-manifest.json').write_text(json.dumps(self.manifest))

    def assemble(self):
        self.overlay.assemble(self.module, self.blocker, self.supervisor, self.helper, self.output, pathlib.Path(__file__).parent.parent / 'bootstrap/argon-miyoo-loop.ko')

    def test_verified_overlay_is_early_only(self):
        self.assemble()
        with zipfile.ZipFile(self.output) as archive:
            self.assertIn('boot/10-argon-early.ko', archive.namelist())
            self.assertEqual(set(archive.namelist()), {
                'boot/00-argon-miyoo-loop.ko', 'boot/10-argon-early.ko', '.tmp_update/runtime.sh',
                'boot/argon-supervisor', 'boot/argon-early-start',
                'boot/argon-early-build-manifest.json'})
            self.assertNotIn('.tmp_update/updater', archive.namelist())
            self.assertEqual(archive.read('boot/argon-supervisor'), self.supervisor.read_bytes())
            self.assertNotIn('.config/argon-early-boot-mode', archive.namelist())
            self.assertEqual(archive.read('.tmp_update/runtime.sh'), self.blocker.read_bytes())
            self.assertTrue(archive.getinfo('.tmp_update/runtime.sh').external_attr >> 16 & 0o111)

    def test_old_helper_path_rejected_even_with_matching_digest(self):
        self.binary.write_bytes(self.binary.read_bytes().replace(
            b'/mnt/SDCARD/boot/argon-early-start', b'/mnt/SDCARD/.tmp_update/argon-early-start'))
        self.manifest['module_sha256'] = hashlib.sha256(self.binary.read_bytes()).hexdigest()
        self.write_manifest()
        with self.assertRaisesRegex(ValueError, 'helper path'):
            self.assemble()

    def test_unverified_loop_module_rejected(self):
        loop = self.root / 'loop.ko'
        loop.write_bytes(b'unverified module')
        with self.assertRaisesRegex(ValueError, 'loop module digest'):
            self.overlay.assemble(self.module, self.blocker, self.supervisor, self.helper, self.output, loop)
        self.assertFalse(self.output.exists())

    def test_deployment_stages_only_boot_files_and_stock_blocker(self):
        destination = self.root / 'dist'
        self.overlay.stage(self.module, self.blocker, self.supervisor, self.helper,
                           pathlib.Path(__file__).parent.parent / 'bootstrap/argon-miyoo-loop.ko', destination)
        self.assertEqual({str(path.relative_to(destination)) for path in destination.rglob('*') if path.is_file()}, {
            'boot/00-argon-miyoo-loop.ko', 'boot/10-argon-early.ko',
            'boot/argon-early-start', 'boot/argon-supervisor', '.tmp_update/runtime.sh'})
        self.assertEqual((destination / 'boot/argon-supervisor').read_bytes(), self.supervisor.read_bytes())
        self.assertEqual((destination / '.tmp_update/runtime.sh').read_bytes(), self.blocker.read_bytes())

    def test_modified_module_rejected(self):
        self.binary.write_bytes(self.binary.read_bytes() + b'changed')
        with self.assertRaises(ValueError):
            self.assemble()
        self.assertFalse(self.output.exists())

    def test_wrong_vermagic_rejected(self):
        self.binary.write_bytes(self.binary.read_bytes().replace(b'4.9.84', b'4.9.85'))
        self.manifest['module_sha256'] = hashlib.sha256(self.binary.read_bytes()).hexdigest()
        self.write_manifest()
        with self.assertRaises(ValueError):
            self.assemble()

    def test_unverified_kernel_rejected(self):
        self.manifest['kernel_sha256'] = 'unverified'
        self.write_manifest()
        with self.assertRaises(ValueError):
            self.assemble()

    def test_missing_supervisor_rejected(self):
        self.supervisor.unlink()
        with self.assertRaises(FileNotFoundError):
            self.assemble()

if __name__ == '__main__':
    unittest.main()

"""Verify diagnostic and enabled dispatch with isolated card fixtures."""
import os
import pathlib
import subprocess
import sys
import tempfile
import unittest

SCRIPT = pathlib.Path(sys.argv.pop(1)).resolve()
COORDINATOR = pathlib.Path(sys.argv.pop(1)).resolve()

class HelperTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.temp.name)
        (self.root / '.tmp_update').mkdir()
        (self.root / '.config').mkdir()
        self.env = {'ARGON_ROOT': str(self.root), 'ARGON_BOOT_STATE_DIR': str(self.root / 'state')}
        (self.root / '.tmp_update/updater').write_text('#!/bin/sh\necho supervised > "$ARGON_ROOT/invoked"\nexit 0\n')
        (self.root / '.tmp_update/argon-boot').symlink_to(COORDINATOR)

    def tearDown(self):
        self.temp.cleanup()

    def run_helper(self):
        return subprocess.run(['/bin/sh', str(SCRIPT)], cwd='/', env=self.env,
                              capture_output=True, text=True)

    def mode(self, value):
        (self.root / '.config/argon-early-boot-mode').write_text(value + '\n')

    def test_default_diagnostic_empty_environment(self):
        self.assertEqual(self.run_helper().returncode, 0)
        self.assertIn('helper-entry', (self.root / '.logs/argon-early-boot.log').read_text())
        self.assertFalse((self.root / 'invoked').exists())
        self.assertFalse((self.root / 'state').exists())

    def test_enabled_launch(self):
        self.mode('launch')
        self.assertEqual(self.run_helper().returncode, 0)
        self.assertEqual((self.root / 'invoked').read_text(), 'supervised\n')

    def test_pending_update_defers_to_normal_entry(self):
        self.mode('launch')
        (self.root / 'argon.zip').touch()
        self.assertEqual(self.run_helper().returncode, 0)
        self.assertFalse((self.root / 'invoked').exists())

    def test_disabled_autostart(self):
        self.mode('launch')
        (self.root / '.config/argon-disable-autostart').touch()
        self.assertEqual(self.run_helper().returncode, 0)
        self.assertFalse((self.root / 'invoked').exists())

    def test_malformed_mode(self):
        self.mode('unexpected')
        self.assertNotEqual(self.run_helper().returncode, 0)
        self.assertFalse((self.root / 'invoked').exists())

    def test_unwritable_log_path(self):
        (self.root / '.logs').touch()
        self.assertNotEqual(self.run_helper().returncode, 0)
        self.assertFalse((self.root / 'invoked').exists())

if __name__ == '__main__':
    unittest.main()

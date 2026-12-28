"""Verify direct early-only supervision with isolated card fixtures."""
import pathlib
import subprocess
import sys
import tempfile
import unittest

SCRIPT = pathlib.Path(sys.argv.pop(1)).resolve()

class HelperTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.temp.name)
        (self.root / 'boot').mkdir()
        (self.root / '.tmp_update').mkdir()
        (self.root / '.config').mkdir()
        self.env = {'ARGON_ROOT': str(self.root)}
        (self.root / 'boot/argon-supervisor').write_text(
            '#!/bin/sh\nprintf "supervised\\n" >> "$ROOT/invoked"\nexit 0\n')

    def tearDown(self):
        self.temp.cleanup()

    def run_helper(self):
        return subprocess.run(['/bin/sh', str(SCRIPT)], cwd='/', env=self.env,
                              capture_output=True, text=True)

    def test_default_direct_launch_empty_environment(self):
        self.assertEqual(self.run_helper().returncode, 0)
        self.assertEqual((self.root / 'invoked').read_text(), 'supervised\n')
        self.assertIn('helper-entry', (self.root / '.logs/argon-early-boot.log').read_text())

    def test_existing_mode_and_coordinator_are_unused(self):
        (self.root / '.config/argon-early-boot-mode').write_text('diagnostic\n')
        (self.root / '.tmp_update/argon-boot').write_text('must not run')
        self.assertEqual(self.run_helper().returncode, 0)
        self.assertEqual((self.root / 'invoked').read_text(), 'supervised\n')

    def test_pending_maintenance_runs_supervisor(self):
        (self.root / 'argon.zip').touch()
        (self.root / '.updates').mkdir()
        (self.root / '.updates/profile-journal').touch()
        self.assertEqual(self.run_helper().returncode, 0)
        self.assertEqual((self.root / 'invoked').read_text(), 'supervised\n')

    def test_missing_supervisor_returns_failure(self):
        (self.root / 'boot/argon-supervisor').unlink()
        self.assertNotEqual(self.run_helper().returncode, 0)
        self.assertFalse((self.root / 'invoked').exists())

if __name__ == '__main__':
    unittest.main()

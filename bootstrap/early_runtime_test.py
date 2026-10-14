"""Check the early supervisor's command polling and timeout behavior."""
import os
import pathlib
import signal
import subprocess
import tempfile
import time
import unittest

SUPERVISOR = pathlib.Path(__file__).with_name('argon-supervisor')

class RuntimeTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.temp.name)
        text = SUPERVISOR.read_text()
        prefix = text[:text.index('\nselect_release()')]
        self.script = self.root / 'command.sh'
        self.script.write_text(prefix + '\nruntime_command "$@"\nexit $?\n')
        self.env = dict(os.environ, ARGON_ROOT=str(self.root))

    def tearDown(self):
        self.temp.cleanup()

    def run_command(self, command):
        start = time.monotonic()
        result = subprocess.run(['/bin/sh', str(self.script)] + command, env=self.env,
                                capture_output=True, timeout=5)
        return result, time.monotonic() - start

    def test_supervisor_never_checks_or_loads_loop(self):
        source = SUPERVISOR.read_text()
        self.assertNotIn('/proc/devices', source)
        self.assertNotIn('insmod', source)

    def test_fast_command_returns_without_one_second_delay(self):
        result, elapsed = self.run_command(['/bin/sh', '-c', 'sleep 0.02; exit 17'])
        self.assertEqual(result.returncode, 17)
        self.assertLess(elapsed, 0.5)

    def test_two_second_timeout_remains(self):
        command = self.root / 'wait.sh'
        command.write_text('#!/bin/sh\necho $$ > "$ARGON_ROOT/child-pid"\nexec sleep 20\n')
        result, elapsed = self.run_command(['/bin/sh', str(command)])
        self.assertEqual(result.returncode, 124)
        self.assertGreaterEqual(elapsed, 1.9)
        self.assertLess(elapsed, 3.5)
        self.assertIn('runtime command timed out', (self.root / '.logs/argon-supervisor.log').read_text())
        pid = int((self.root / 'child-pid').read_text())
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return
        os.kill(pid, signal.SIGKILL)
        self.fail('timed-out command remained alive')

if __name__ == '__main__':
    unittest.main()

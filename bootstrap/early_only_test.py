"""Exercise the stock runtime branch with the permanent blocker."""
import os
import pathlib
import signal
import subprocess
import tempfile
import time
import unittest

BLOCKER = pathlib.Path(__file__).with_name('argon-stock-block')
HELPER = pathlib.Path(__file__).with_name('argon-early-start')
STOCK_BRANCH = '''
if [ -d "$ROOT/.tmp_update" ]; then
    if [ -f "$ROOT/.tmp_update/runtime.sh" ]; then
        chmod a+x "$ROOT/.tmp_update/runtime.sh"
        "$ROOT/.tmp_update/runtime.sh"
    else
        "$ROOT/.tmp_update/updater"
        rm -rf "$ROOT/.tmp_update"
    fi
fi
printf returned > "$ROOT/stock-returned"
'''

class BlockerTests(unittest.TestCase):
    def setUp(self):
        self.assertTrue(BLOCKER.is_file(), 'permanent stock blocker has not been implemented')
        self.temp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.temp.name)
        directory = self.root / '.tmp_update'
        directory.mkdir()
        (self.root / 'boot').mkdir()
        for name in ('runtime.sh',):
            script = directory / name
            script.write_bytes(BLOCKER.read_bytes())
            script.chmod(0o755)
        self.sentinel = directory / 'preserved'
        self.sentinel.touch()
        self.env = dict(os.environ, ARGON_ROOT=str(self.root), ROOT=str(self.root))
        self.processes = []

    def tearDown(self):
        for process in self.processes:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            process.wait()
        self.temp.cleanup()

    def start_stock(self, direct=False):
        command = ['/bin/sh', str(self.root / '.tmp_update/runtime.sh')] if direct else ['/bin/sh', '-c', STOCK_BRANCH]
        report = self.root / '.logs/argon-stock-block.log'
        previous_size = report.stat().st_size if report.exists() else 0
        process = subprocess.Popen(command, env=self.env, start_new_session=True,
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.processes.append(process)
        deadline = time.monotonic() + 3
        while not report.exists() or report.stat().st_size <= previous_size:
            if process.poll() is not None or time.monotonic() > deadline:
                self.fail('stock blocker did not reach its wait loop')
            time.sleep(0.01)
        return process

    def assert_blocked(self, process):
        time.sleep(0.08)
        self.assertIsNone(process.poll())
        self.assertTrue(self.sentinel.exists())
        self.assertFalse((self.root / 'stock-returned').exists())

    def test_stock_runtime_never_deletes_folder(self):
        self.assert_blocked(self.start_stock())

    def test_updater_replacement_cannot_escape_runtime_branch(self):
        process = self.start_stock()
        replacement = self.root / 'replacement'
        replacement.write_text('#!/bin/sh\nprintf legacy > "$ROOT/legacy-started"\nexit 0\n')
        replacement.chmod(0o755)
        replacement.replace(self.root / '.tmp_update/updater')
        self.assert_blocked(process)
        self.assertFalse((self.root / 'legacy-started').exists())
        self.assert_blocked(self.start_stock())

    def test_supervisor_exit_does_not_release_stock(self):
        supervisor = self.root / 'boot/argon-supervisor'
        supervisor.write_text('#!/bin/sh\nprintf once >> "$ROOT/launched"\nexit 0\n')
        process = self.start_stock()
        result = subprocess.run(['/bin/sh', str(HELPER)], env=self.env, capture_output=True)
        self.assertEqual(result.returncode, 0)
        self.assertEqual((self.root / 'launched').read_text(), 'once')
        self.assert_blocked(process)

    def test_missing_supervisor_does_not_release_stock(self):
        process = self.start_stock()
        result = subprocess.run(['/bin/sh', str(HELPER)], env=self.env, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assert_blocked(process)

    def test_blocker_ignores_hup_int_term(self):
        process = self.start_stock(direct=True)
        for number in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
            os.killpg(process.pid, number)
            self.assert_blocked(process)

    def test_blocker_survives_log_failure(self):
        (self.root / '.logs').touch()
        process = subprocess.Popen(['/bin/sh', '-c', STOCK_BRANCH], env=self.env,
                                   start_new_session=True, stdout=subprocess.DEVNULL,
                                   stderr=subprocess.DEVNULL)
        self.processes.append(process)
        self.assert_blocked(process)

    def test_blocker_survives_sleep_failure(self):
        directory = self.root / 'bin'
        directory.mkdir()
        sleep = directory / 'sleep'
        sleep.write_text('#!/bin/sh\n/bin/sleep 0.01\nexit 1\n')
        sleep.chmod(0o755)
        self.env['PATH'] = str(directory) + ':' + os.environ['PATH']
        self.assert_blocked(self.start_stock())

if __name__ == '__main__':
    unittest.main()

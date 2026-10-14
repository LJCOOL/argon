"""Exercise startup ownership with real coordinator processes."""
import os
import pathlib
import signal
import subprocess
import sys
import tempfile
import time
import unittest

BINARY = pathlib.Path(sys.argv.pop(1)).resolve()

class OwnershipTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.temp.name)
        self.state = self.root / 'state'
        self.events = self.root / 'events'
        self.release = self.root / 'release'
        self.updater = self.root / 'updater'
        self.updater.write_text('#!/bin/sh\necho start >> "$ARGON_ROOT/events"\n'
                                'while [ ! -f "$ARGON_ROOT/release" ]; do sleep 0.02; done\n'
                                'exit "${TEST_STATUS:-0}"\n')
        self.processes = []

    def tearDown(self):
        self.release.touch()
        for process in self.processes:
            try:
                process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
        self.temp.cleanup()

    def start(self, mode, **env):
        process = subprocess.Popen([str(BINARY), '--entry', mode, '--root', str(self.root),
                                    '--updater', str(self.updater), '--state-dir', str(self.state)],
                                   env=dict(os.environ, **env), stdout=subprocess.DEVNULL,
                                   stderr=subprocess.DEVNULL)
        self.processes.append(process)
        return process

    def wait_for(self, predicate):
        deadline = time.monotonic() + 3
        while not predicate():
            if time.monotonic() > deadline:
                self.fail('timed out waiting for observable startup state')
            time.sleep(0.01)

    def count(self):
        return len(self.events.read_text().splitlines()) if self.events.exists() else 0

    def test_early_owner_normal_waits(self):
        owner = self.start('early', TEST_STATUS='75')
        self.wait_for(lambda: self.count() == 1)
        waiter = self.start('normal')
        time.sleep(0.1)
        self.assertIsNone(waiter.poll())
        self.assertEqual(self.count(), 1)
        self.release.touch()
        self.assertEqual(owner.wait(timeout=3), 75)
        self.assertEqual(waiter.wait(timeout=3), 75)
        self.assertEqual(self.count(), 1)

    def test_normal_owner_early_exits(self):
        owner = self.start('normal')
        self.wait_for(lambda: self.count() == 1)
        self.assertEqual(self.start('early').wait(timeout=3), 0)
        self.assertEqual(self.count(), 1)
        self.release.touch()
        self.assertEqual(owner.wait(timeout=3), 0)

    def test_completion_prevents_relaunch(self):
        self.release.touch()
        for status in (0, 1, 75, 129, 130, 143):
            with self.subTest(status=status):
                state = self.state
                self.state = self.root / ('state-' + str(status))
                self.assertEqual(self.start('early', TEST_STATUS=str(status)).wait(timeout=3), status)
                self.assertEqual(self.start('normal').wait(timeout=3), status)
                self.state = state
        self.assertEqual(self.count(), 6)

    def test_owner_killed_child_alive(self):
        owner = self.start('early')
        self.wait_for(lambda: self.count() == 1)
        owner.kill()
        owner.wait()
        waiter = self.start('normal')
        time.sleep(0.1)
        self.assertIsNone(waiter.poll())
        self.assertEqual(self.count(), 1)
        self.release.touch()
        time.sleep(0.1)
        self.assertIsNone(waiter.poll())
        self.assertEqual(self.count(), 1)
        waiter.terminate()
        self.assertEqual(waiter.wait(timeout=3), 143)

    def test_stale_metadata_never_grants_ownership(self):
        self.state.mkdir()
        (self.state / 'started').write_text('stale')
        waiter = self.start('normal')
        time.sleep(0.1)
        self.assertIsNone(waiter.poll())
        self.assertEqual(self.count(), 0)
        waiter.terminate()
        self.assertEqual(waiter.wait(timeout=3), 143)

    def test_pre_supervisor_failure_allows_normal(self):
        self.updater.unlink()
        self.assertEqual(self.start('early').wait(timeout=3), 1)
        self.updater.write_text('#!/bin/sh\necho start >> "$ARGON_ROOT/events"\nexit 0\n')
        self.assertEqual(self.start('normal').wait(timeout=3), 0)
        self.assertEqual(self.count(), 1)

    def test_malformed_completion_holds_boot(self):
        self.state.mkdir()
        (self.state / 'completion').write_text('invalid')
        waiter = self.start('normal')
        time.sleep(0.1)
        self.assertIsNone(waiter.poll())
        self.assertEqual(self.count(), 0)
        waiter.terminate()
        self.assertEqual(waiter.wait(timeout=3), 143)

    def test_cli_validation_has_no_side_effects(self):
        result = subprocess.run([str(BINARY), '--entry', 'garbage'], check=False)
        self.assertEqual(result.returncode, 2)
        self.assertFalse(self.state.exists())

    def test_late_maintenance_deferral_allows_normal(self):
        self.updater.write_text('#!/bin/sh\nif [ "$ARGON_BOOT_ENTRY" = early ]; then exit 125; fi\necho start >> "$ARGON_ROOT/events"\nexit 0\n')
        self.assertEqual(self.start('early').wait(timeout=3), 125)
        self.assertEqual(self.start('normal').wait(timeout=3), 0)
        self.assertEqual(self.count(), 1)

    def test_pending_update_early_defers_normal_owns(self):
        (self.root / 'argon.zip').touch()
        self.assertEqual(self.start('early').wait(timeout=3), 0)
        self.assertEqual(self.count(), 0)
        self.release.touch()
        self.assertEqual(self.start('normal').wait(timeout=3), 0)
        self.assertEqual(self.count(), 1)

    def test_bootstrap_replaced_during_update(self):
        owner = self.start('early')
        self.wait_for(lambda: self.count() == 1)
        replacement = self.root / 'replacement'
        replacement.write_text('#!/bin/sh\necho duplicate >> "$ARGON_ROOT/events"\nexit 0\n')
        replacement.replace(self.updater)
        waiter = self.start('normal')
        self.release.touch()
        self.assertEqual(owner.wait(timeout=3), 0)
        self.assertEqual(waiter.wait(timeout=3), 0)
        self.assertEqual(self.events.read_text(), 'start\n')

    def test_log_write_failure_does_not_break_completion(self):
        (self.root / '.logs').touch()
        self.release.touch()
        self.assertEqual(self.start('early').wait(timeout=3), 0)
        self.assertEqual(self.start('normal').wait(timeout=3), 0)
        self.assertEqual(self.count(), 1)

    def test_signal_forwarding(self):
        self.updater.write_text('#!/bin/sh\ntrap "exit 143" TERM\ntrap "exit 130" INT\ntrap "exit 129" HUP\n'
                                'echo start >> "$ARGON_ROOT/events"\nwhile :; do sleep 0.02; done\n')
        for number, status in ((signal.SIGTERM, 143), (signal.SIGINT, 130), (signal.SIGHUP, 129)):
            with self.subTest(signal=number):
                self.state = self.root / ('signal-' + str(number))
                previous = self.count()
                owner = self.start('early')
                self.wait_for(lambda: self.count() == previous + 1)
                waiter = self.start('normal')
                time.sleep(0.1)
                waiter.send_signal(number)
                self.assertEqual(owner.wait(timeout=3), status)
                self.assertEqual(waiter.wait(timeout=3), status)

if __name__ == '__main__':
    unittest.main()

#!/bin/sh
set -eu
zig build test package-tests runtime-image-tests early-only-tests early-helper-tests early-overlay-tests brick-probe-tests
sh bootstrap/updater_test.sh
ARGON_TEST_SUPERVISOR="$PWD/bootstrap/argon-supervisor" sh bootstrap/updater_test.sh
sh bootstrap/brick_hook_test.sh
sh tools/brick_probe/gates_test.sh
sh tools/record/make_webp_test.sh

#!/bin/sh
set -eu
zig build test package-tests runtime-image-tests early-only-tests early-runtime-tests early-helper-tests early-module-tests early-overlay-tests
sh bootstrap/updater_test.sh
ARGON_TEST_SUPERVISOR="$PWD/bootstrap/argon-supervisor" sh bootstrap/updater_test.sh

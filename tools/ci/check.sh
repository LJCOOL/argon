#!/bin/sh
set -eu
zig build test package-tests runtime-image-tests early-only-tests early-helper-tests early-overlay-tests xu-boot-tests
zig build -Ddevice=xu_mini_m -Doptimize=ReleaseFast
sh bootstrap/updater_test.sh
ARGON_TEST_SUPERVISOR="$PWD/bootstrap/argon-supervisor" sh bootstrap/updater_test.sh
sh bootstrap/brick_hook_test.sh
sh bootstrap/xu_start_test.sh
sh bootstrap/xu_hook_test.sh
sh bootstrap/xu_install_test.sh
sh tools/record/make_webp_test.sh
sh bootstrap/xu/probe_test.sh
sh tools/ci/display_owner_check.sh

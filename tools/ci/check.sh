#!/bin/sh
set -eu
zig build test package-tests runtime-image-tests early-only-tests early-helper-tests early-overlay-tests xu-boot-tests
for device in flip brick xu_mini_m; do
    zig build -Ddevice="$device" -Doptimize=ReleaseFast
done
sh bootstrap/updater_test.sh
ARGON_TEST_SUPERVISOR="$PWD/bootstrap/argon-supervisor" sh bootstrap/updater_test.sh
sh bootstrap/brick_hook_test.sh
sh bootstrap/xu_start_test.sh
sh bootstrap/xu_hook_test.sh
sh bootstrap/xu_install_test.sh
sh tools/record/make_webp_test.sh
sh tools/stage_licenses_test.sh
sh tools/ci/display_owner_check.sh
sh tools/dev/dev_test.sh
sh tests/core_stamp_test.sh

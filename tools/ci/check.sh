#!/bin/sh
set -eu
cleanup() {
    status=$?
    trap - EXIT
    if command -v zig >/dev/null 2>&1; then
        cleanup_status=0
        zig build clean || cleanup_status=$?
        if [ "$status" -eq 0 ]; then status=$cleanup_status; fi
    fi
    exit "$status"
}
trap cleanup EXIT
zig build test package-tests runtime-image-tests
sh bootstrap/updater_test.sh

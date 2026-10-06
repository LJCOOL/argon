#!/bin/sh
set -eu
zig build test package-tests runtime-image-tests
sh bootstrap/updater_test.sh

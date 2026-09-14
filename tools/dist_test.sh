#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
cd "$SCRIPT_DIR/.."

test -s dist/argon.zip
test -x dist/.tmp_update/updater
test -x dist/.tmp_update/argon-update
unzip -t dist/argon.zip >/dev/null

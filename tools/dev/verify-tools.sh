#!/bin/sh
set -eu
: "${1:?usage: verify-tools.sh BIN_DIRECTORY}"
ci_bin=$1
[ "$("$ci_bin/zig" version)" = 0.16.0 ] || { echo 'unexpected Zig version' >&2; exit 1; }
for tool in mksquashfs unsquashfs; do
    status=0
    banner=$("$ci_bin/$tool" -version 2>&1) || status=$?
    if [ "$status" -ne 0 ]; then
        [ "$tool" = unsquashfs ] && [ "$status" -eq 1 ] || {
            echo "$tool version command failed: $status" >&2
            exit 1
        }
    fi
    first_line=$(printf '%s\n' "$banner" | head -n 1)
    case "$first_line" in
        "$tool version 4.7.5 "*) printf '%s\n' "$first_line" ;;
        *) echo "unexpected $tool version: $first_line" >&2; exit 1 ;;
    esac
done

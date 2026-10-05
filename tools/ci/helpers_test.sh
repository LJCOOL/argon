#!/bin/sh
set -eu
ci_dir=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT HUP INT TERM

expect_tag() {
    actual=$(sh "$ci_dir/version.sh" "$1")
    expected=$(printf 'version=%s\nprerelease=%s' "$2" "$3")
    [ "$actual" = "$expected" ] || { echo "wrong output for $1" >&2; exit 1; }
}
expect_tag v1.2.3 1.2.3 false
expect_tag v1.2.3B4 1.2.3B4 true
expect_tag v4294967295.0.0B4294967295 4294967295.0.0B4294967295 true
expect_tag v0001.02.3 0001.02.3 false
for tag in 1.2.3 v1.2 v1.2.3extra v1.2.3B v1.2.3B-1 v1.2.3b1 v1.2.3.4 v4294967296.0.0 v1.2.3B4294967296 'v1.2.3;echo bad' 'v1\0562\0563'; do
    if sh "$ci_dir/version.sh" "$tag" >/dev/null 2>&1; then
        echo "accepted invalid tag: $tag" >&2
        exit 1
    fi
done
mkdir -p "$fixture/tools"
cat > "$fixture/tools/zig" <<'STUB'
#!/bin/sh
printf '0.16.0\n'
STUB
for tool in mksquashfs unsquashfs; do
    cat > "$fixture/tools/$tool" <<'STUB'
#!/bin/sh
tool=${0##*/}
printf '%s version %s (2026/03/01)\n' "$tool" "${SQUASHFS_VERSION:-4.7.5}"
if [ "$tool" = unsquashfs ]; then exit "${UNSQUASHFS_STATUS:-1}"; fi
STUB
done
chmod +x "$fixture/tools/"*
sh "$ci_dir/verify-tools.sh" "$fixture/tools"
if SQUASHFS_VERSION=4.7.4 sh "$ci_dir/verify-tools.sh" "$fixture/tools" >/dev/null 2>&1; then
    echo 'accepted wrong SquashFS version' >&2
    exit 1
fi
if UNSQUASHFS_STATUS=2 sh "$ci_dir/verify-tools.sh" "$fixture/tools" >/dev/null 2>&1; then
    echo 'accepted unexpected tool failure' >&2
    exit 1
fi
mkdir -p "$fixture/bin" "$fixture/bootstrap"
cat > "$fixture/bin/zig" <<'STUB'
#!/bin/sh
[ "$1" = build ] || exit 99
case "$2" in
    test)
        [ "$*" = 'build test package-tests runtime-image-tests' ] || exit 99
        exit "${CHECK_STATUS:-0}" ;;
    clean)
        touch "$CLEAN_MARKER"
        exit "${CLEAN_STATUS:-0}" ;;
    *) exit 99 ;;
esac
STUB
chmod +x "$fixture/bin/zig"
cat > "$fixture/bootstrap/updater_test.sh" <<'STUB'
#!/bin/sh
touch "$BOOTSTRAP_MARKER"
exit "${BOOTSTRAP_STATUS:-0}"
STUB
export PATH="$fixture/bin:$PATH"
export CLEAN_MARKER="$fixture/cleaned" BOOTSTRAP_MARKER="$fixture/bootstrap-ran"
cd "$fixture"
sh "$ci_dir/check.sh"
[ -f "$CLEAN_MARKER" ] && [ -f "$BOOTSTRAP_MARKER" ]
for scenario in check bootstrap cleanup both; do
    rm -f "$CLEAN_MARKER" "$BOOTSTRAP_MARKER"
    CHECK_STATUS=0 BOOTSTRAP_STATUS=0 CLEAN_STATUS=0
    case "$scenario" in
        check) CHECK_STATUS=17 ;;
        bootstrap) BOOTSTRAP_STATUS=19 ;;
        cleanup) CLEAN_STATUS=23 ;;
        both) CHECK_STATUS=17; CLEAN_STATUS=23 ;;
    esac
    export CHECK_STATUS BOOTSTRAP_STATUS CLEAN_STATUS
    status=0
    sh "$ci_dir/check.sh" || status=$?
    [ "$status" -ne 0 ] && [ -f "$CLEAN_MARKER" ] || { echo "$scenario lost failure or cleanup" >&2; exit 1; }
    case "$scenario" in
        check|both) [ "$status" -eq 17 ] && [ ! -f "$BOOTSTRAP_MARKER" ] ;;
        bootstrap) [ "$status" -eq 19 ] ;;
        cleanup) [ "$status" -eq 23 ] ;;
    esac
done
printf 'CI helper fixtures passed\n'

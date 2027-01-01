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
expect_tag v1.0.0-beta.5 1.0.0-beta.5 true
expect_tag v1.0.0-beta.4294967295 1.0.0-beta.4294967295 true
for tag in 1.2.3 v1.2 v1.2.3extra v1.2.3B v1.2.3B-1 v1.2.3b1 v1.2.3-beta v1.2.3-beta. v1.2.3-beta.1x v1.2.3-alpha.1 v1.2.3-beta.4294967296 v1.2.3B1-beta.1 v1.2.3.4 v4294967296.0.0 v1.2.3B4294967296 'v1.2.3;echo bad' 'v1\0562\0563'; do
    if sh "$ci_dir/version.sh" "$tag" >/dev/null 2>&1; then
        echo "accepted invalid tag: $tag" >&2
        exit 1
    fi
done
sh "$ci_dir/display_owner_check.sh"
owner_root="$fixture/owner"
mkdir -p "$owner_root/src/launcher" "$owner_root/src/devices/display"
printf 'const x = config.fb_device;\n' > "$owner_root/src/devices/display/ok.zig"
printf '// config.fb_device in a comment\n' > "$owner_root/src/launcher/note.zig"
printf 'const x = config.fb_device;\n' > "$owner_root/src/launcher/x_test.zig"
sh "$ci_dir/display_owner_check.sh" "$owner_root"
for token in 'config.fb_device' 'c.fb_device' '"/dev/fb0"' FBIOPAN_DISPLAY FBIOPUT_VSCREENINFO 'fb.setupMultiBuffer(fd, &v, 3)' 'fb.setupDoubleBuffer(fd, &v)' 'fb.panToPage(fd, &v, 0)' 'ops.pan(fd, &v)' 0x4601 0x4606; do
    printf 'const x = %s;\n' "$token" > "$owner_root/src/launcher/planted.zig"
    if sh "$ci_dir/display_owner_check.sh" "$owner_root" >/dev/null 2>&1; then
        echo "display owner check accepted $token outside the allowlist" >&2
        exit 1
    fi
done
printf 'const x = c.fb_device; // display-owner-exception: fixture\n' > "$owner_root/src/launcher/planted.zig"
sh "$ci_dir/display_owner_check.sh" "$owner_root"
printf '// display-owner-exception: fixture\nconst x = c.fb_device;\n' > "$owner_root/src/launcher/planted.zig"
sh "$ci_dir/display_owner_check.sh" "$owner_root"
printf 'const x = 1;\n// display-owner-exception: fixture\n\nconst x = c.fb_device;\n' > "$owner_root/src/launcher/planted.zig"
if sh "$ci_dir/display_owner_check.sh" "$owner_root" >/dev/null 2>&1; then
    echo "display owner check accepted a distant exception marker" >&2
    exit 1
fi
rm -f "$owner_root/src/launcher/planted.zig"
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
sh "$ci_dir/../dev/verify-tools.sh" "$fixture/tools"
if SQUASHFS_VERSION=4.7.4 sh "$ci_dir/../dev/verify-tools.sh" "$fixture/tools" >/dev/null 2>&1; then
    echo 'accepted wrong SquashFS version' >&2
    exit 1
fi
if UNSQUASHFS_STATUS=2 sh "$ci_dir/../dev/verify-tools.sh" "$fixture/tools" >/dev/null 2>&1; then
    echo 'accepted unexpected tool failure' >&2
    exit 1
fi
mkdir -p "$fixture/bin" "$fixture/bootstrap"
cat > "$fixture/bin/zig" <<'STUB'
#!/bin/sh
[ "$1" = build ] || exit 99
case "$2" in
    test)
        [ "$*" = 'build test package-tests runtime-image-tests early-only-tests early-helper-tests early-overlay-tests xu-boot-tests' ] || exit 99
        exit "${CHECK_STATUS:-0}" ;;
    -Ddevice=*)
        [ "$*" = "build $2 -Doptimize=ReleaseFast" ] || exit 99
        printf '%s\n' "${2#-Ddevice=}" >> "$DEVICES_BUILT"
        exit 0 ;;
    clean)
        touch "$CLEAN_MARKER"
        exit 99 ;;
    *) exit 99 ;;
esac
STUB
chmod +x "$fixture/bin/zig"
mkdir -p "$fixture/tools/ci" "$fixture/tools/dev" "$fixture/tools/record" "$fixture/bootstrap/xu" "$fixture/tests"
for script in tools/ci/display_owner_check.sh bootstrap/brick_hook_test.sh bootstrap/xu_start_test.sh bootstrap/xu_hook_test.sh bootstrap/xu_install_test.sh tools/record/make_webp_test.sh tools/stage_licenses_test.sh tools/dev/dev_test.sh tests/core_stamp_test.sh; do
    printf '#!/bin/sh\nexit 0\n' > "$fixture/$script"
done
cat > "$fixture/bootstrap/updater_test.sh" <<'STUB'
#!/bin/sh
touch "$BOOTSTRAP_MARKER"
exit "${BOOTSTRAP_STATUS:-0}"
STUB
export PATH="$fixture/bin:$PATH"
export CLEAN_MARKER="$fixture/cleaned" BOOTSTRAP_MARKER="$fixture/bootstrap-ran" DEVICES_BUILT="$fixture/devices-built"
cd "$fixture"
sh "$ci_dir/check.sh"
[ ! -f "$CLEAN_MARKER" ] && [ -f "$BOOTSTRAP_MARKER" ]
[ "$(cat "$DEVICES_BUILT")" = "$(printf 'flip\nbrick\nxu_mini_m')" ] || { echo 'check.sh did not build every device' >&2; exit 1; }
for scenario in check bootstrap; do
    rm -f "$CLEAN_MARKER" "$BOOTSTRAP_MARKER"
    CHECK_STATUS=0 BOOTSTRAP_STATUS=0
    case "$scenario" in
        check) CHECK_STATUS=17 ;;
        bootstrap) BOOTSTRAP_STATUS=19 ;;
    esac
    export CHECK_STATUS BOOTSTRAP_STATUS
    status=0
    sh "$ci_dir/check.sh" || status=$?
    [ "$status" -ne 0 ] && [ ! -f "$CLEAN_MARKER" ] || { echo "$scenario lost failure or cleaned sources" >&2; exit 1; }
    case "$scenario" in
        check) [ "$status" -eq 17 ] && [ ! -f "$BOOTSTRAP_MARKER" ] ;;
        bootstrap) [ "$status" -eq 19 ] ;;
    esac
done
printf 'CI helper fixtures passed\n'

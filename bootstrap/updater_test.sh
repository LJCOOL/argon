#!/bin/sh
set -eu
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
SUPERVISOR=${ARGON_TEST_SUPERVISOR:-$SCRIPT_DIR/updater}
TMP=$(mktemp -d /tmp/argon-supervisor-test.XXXXXX)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
PROFILE=armv7-neon-gnueabihf-glibc217
fail() { printf 'FAIL: %s\n' "$*" >&2; cat "${CARD:-/dev/null}/log" "${CARD:-/dev/null}/output" "${EVENTS:-/dev/null}" >&2 2>/dev/null || :; exit 1; }
contains() { grep -F "$1" "$2" > /dev/null || fail "$1 missing from $2"; }
prepare() {
    CARD=$TMP/$1
    if [ "$SUPERVISOR" = "$SCRIPT_DIR/argon-supervisor" ]; then BOOTSTRAP_DIR=$CARD/boot/bootstrap/$PROFILE
    else BOOTSTRAP_DIR=$CARD/.tmp_update/bootstrap/$PROFILE; fi
    mkdir -p "$BOOTSTRAP_DIR" "$CARD/bin" "$CARD/.updates" "$CARD/.tmp_update/bootstrap/$PROFILE" "$CARD/dev"
    export ARGON_ROOT=$CARD ARGON_SUPERVISOR_LOG=$CARD/log ARGON_LOOP_DEV_ROOT=$CARD/dev ARGON_BLOCK_DRIVERS=$CARD/drivers
    export EVENTS=$CARD/events PROFILE
    export ARGON_BOOT_STATE_DIR=$CARD/coordination
    if [ -n "${ARGON_TEST_COORDINATOR:-}" ]; then
        cp "$ARGON_TEST_COORDINATOR" "$CARD/.tmp_update/argon-boot"
        cp "$SUPERVISOR" "$CARD/.tmp_update/updater"
    fi
    : > "$EVENTS"
    printf '7 loop\n' > "$CARD/drivers"
    printf '%s\n' "${ACTIVE:-1.2.4}" > "$CARD/.updates/active-version"
    unset FAKE_MOUNT FAKE_LAUNCH FAKE_POWEROFF FAKE_HELPER FAKE_PUBLISH_SUPERVISOR ARGON_STABLE_SECONDS ARGON_SUPERVISOR_REEXEC ARGON_PROFILE || :
    export ARGON_RUNTIME_COMMAND_SECONDS=20 ARGON_BACKOFFS=0 ARGON_SAFE_FAILURES=2 ARGON_STOP_GRACE_SECONDS=0
    for version in 1.2.3 "${ACTIVE:-1.2.4}"; do
        release=$CARD/.argon/releases/$version
        mkdir -p "$release/fixture/common" "$release/fixture/profiles/$PROFILE" "$release/.tmp_update"
        printf image > "$release/runtime.sqfs"
        printf module > "$release/.tmp_update/argon-miyoo-loop.ko"
        # MARKER_FORMAT takes the version as its only argument; the default is the single-profile form.
        printf "${MARKER_FORMAT:-version = \"%s\"\nprofile = \"$PROFILE\"\n}" "$version" > "$release/fixture/release.toml"
        printf '[device]\nprofile = "%s"\n' "$PROFILE" > "$release/devices.toml"
        cat > "$release/fixture/profiles/$PROFILE/argon" <<'INNER'
#!/bin/sh
printf 'launch %s\n' "$ARGON_RELEASE_VERSION" >> "$EVENTS"
printf '%s\n' "$DS_R3D_BINS" > "$ARGON_ROOT/raster-bins"
printf '%s\n%s\n%s\n' "$ARGON_COMMON_ROOT" "$ARGON_PROFILE_ROOT" "$LD_LIBRARY_PATH" > "$ARGON_ROOT/environment"
case "${FAKE_LAUNCH:-clean}" in
    clean) exit 0 ;;
    already) exit 75 ;;
    active-fail) [ "$ARGON_RELEASE_VERSION" != 1.2.4 ] || exit 1; exit 0 ;;
    both-fail) exit 1 ;;
    stable)
        if [ ! -f "$ARGON_ROOT/stable-seen" ]; then
            : > "$ARGON_ROOT/stable-seen"
            /bin/sleep 2
        fi
        exit 1 ;;
    wait)
        trap 'printf terminated >> "$ARGON_ROOT/terminated"; exit 143' TERM INT HUP
        while :; do /bin/sleep 1; done ;;
esac
INNER
        chmod 755 "$release/fixture/profiles/$PROFILE/argon"
    done
    cat > "$BOOTSTRAP_DIR/argon-update" <<'INNER'
#!/bin/sh
printf 'helper %s\n' "${1:-update}" >> "$EVENTS"
printf '%s\n%s\n' "$0" "$LD_LIBRARY_PATH" > "$ARGON_ROOT/helper-environment"
[ "${FAKE_HELPER:-}" != failure ] || exit 1
if [ "${1:-}" = --rollback ] || [ -f "$ARGON_ROOT/.updates/rollback" ]; then
    old=$(cat "$ARGON_ROOT/.updates/active-version" 2>/dev/null || :)
    target=$(cat "$ARGON_ROOT/.updates/previous-version") || exit 1
    printf '%s\n' "$target" > "$ARGON_ROOT/.updates/active-version"
    printf '%s\n' "$old" > "$ARGON_ROOT/.updates/previous-version"
    rm -f "$ARGON_ROOT/.updates/rollback"
else
    rm -f "$ARGON_ROOT/argon.zip"
    if [ "${FAKE_PUBLISH_SUPERVISOR:-}" = 1 ]; then
        mkdir -p "$ARGON_ROOT/boot"
        printf '#!/bin/sh\nprintf "published supervisor reexec=%%s\\n" "${ARGON_SUPERVISOR_REEXEC:-}" >> "$EVENTS"\n' > "$ARGON_ROOT/boot/argon-supervisor"
        chmod 644 "$ARGON_ROOT/boot/argon-supervisor"
    fi
fi
INNER
    chmod 755 "$BOOTSTRAP_DIR/argon-update"
    cat > "$CARD/bin/mount" <<'INNER'
#!/bin/sh
printf 'mount %s\n' "$*" >> "$EVENTS"
image=$5
point=$6
version=$(basename "$(dirname "$image")")
case "${FAKE_MOUNT:-}" in
    active-fail) [ "$version" != 1.2.4 ] || exit 1 ;;
    both-fail) exit 1 ;;
    timeout) exec /bin/sleep 20 ;;
esac
cp -Rp "$(dirname "$image")/fixture/." "$point/"
if [ "${FAKE_MOUNT:-}" = wrong-marker ] && [ "$version" = 1.2.4 ]; then
    printf 'wrong\n' > "$point/release.toml"
fi
INNER
    cat > "$CARD/bin/umount" <<'INNER'
#!/bin/sh
printf 'umount %s\n' "$*" >> "$EVENTS"
rm -rf "$1/common" "$1/profiles" "$1/release.toml"
INNER
    cat > "$CARD/bin/insmod" <<'INNER'
#!/bin/sh
printf 'insmod %s\n' "$*" >> "$EVENTS"
printf '7 loop\n' > "$ARGON_BLOCK_DRIVERS"
INNER
    cat > "$CARD/bin/mknod" <<'INNER'
#!/bin/sh
printf 'mknod %s\n' "$*" >> "$EVENTS"
INNER
    cat > "$CARD/bin/busybox" <<'INNER'
#!/bin/sh
printf 'busybox %s\n' "$*" >> "$EVENTS"
[ "${FAKE_POWEROFF:-}" != failure ] || exit 1
INNER
    cat > "$CARD/bin/killall" <<'INNER'
#!/bin/sh
[ "$1" = updateui ] || exit 1
printf stopped > "$ARGON_ROOT/stock-ui-stopped"
INNER
    cat > "$CARD/bin/sync" <<'INNER'
#!/bin/sh
printf 'sync\n' >> "$EVENTS"
INNER
    cat > "$CARD/bin/sleep" <<'INNER'
#!/bin/sh
exec /bin/sleep 0.05
INNER
    chmod 755 "$CARD/bin/"*
}
run_case() {
    early_pid=
    if [ -n "${ARGON_TEST_EARLY:-}" ]; then
        PATH="$CARD/bin:$PATH" "$ARGON_TEST_COORDINATOR" --entry early --root "$CARD" --updater "$CARD/.tmp_update/updater" --state-dir "$ARGON_BOOT_STATE_DIR" > "$CARD/early-output" 2>&1 &
        early_pid=$!
    fi
    PATH="$CARD/bin:$PATH" "$SUPERVISOR" > "$CARD/output" 2>&1 &
    pid=$!
    ticks=0
    while kill -0 "$pid" 2>/dev/null; do
        if grep -q 'busybox poweroff' "$EVENTS" || { [ "${STOP_AFTER_LAUNCH:-0}" = 1 ] && grep -q '^launch' "$EVENTS"; }; then
            /bin/sleep 0.2
            kill -TERM "$pid" 2>/dev/null || :
            break
        fi
        ticks=$((ticks + 1))
        [ "$ticks" -lt 150 ] || { kill -KILL "$pid" 2>/dev/null || :; fail "supervisor hung: $CARD"; }
        /bin/sleep 0.05
    done
    status=0
    wait "$pid" || status=$?
    if [ -n "$early_pid" ]; then
        wait "$early_pid" || :
    fi
}
previous() { printf '1.2.3\n' > "$CARD/.updates/previous-version"; }
shutdown_expected() {
    contains 'busybox poweroff' "$EVENTS"
    contains 'fatal: neither release could launch' "$CARD/log"
    [ "$(grep -c '^launch' "$EVENTS" || :)" -le 2 ] || fail 'release retry loop'
    sync_line=$(grep -n '^sync$' "$EVENTS" | tail -1 | cut -d: -f1)
    power_line=$(grep -n '^busybox poweroff$' "$EVENTS" | head -1 | cut -d: -f1)
    [ "$sync_line" -lt "$power_line" ] || fail 'poweroff preceded sync'
}
CASES=$SCRIPT_DIR/../src/updater/version_cases.txt
for script in "$SCRIPT_DIR/argon-supervisor" "$SCRIPT_DIR/updater" "$SCRIPT_DIR/../tools/make_runtime_image.sh"; do
    sed -n '/^valid_version() (/,/^)/p' "$script" > "$TMP/valid_version.sh"
    [ -s "$TMP/valid_version.sh" ] || fail "$script: valid_version missing"
    . "$TMP/valid_version.sh"
    ! valid_version '' || fail "$script: empty version accepted"
    count=0
    while read -r kind value; do
        case "$kind" in valid|invalid) ;; *) continue ;; esac
        if valid_version "$value"; then actual=valid; else actual=invalid; fi
        [ "$actual" = "$kind" ] || fail "$script: $value expected $kind"
        count=$((count + 1))
    done < "$CASES"
    [ "$count" -ge 10 ] || fail "version table too short"
done
prepare clean; run_case
[ "$status" = 0 ] || fail 'clean launch failed'
contains 'launch 1.2.4' "$EVENTS"
if [ "$SUPERVISOR" = "$SCRIPT_DIR/argon-supervisor" ]; then
    [ "$(cat "$CARD/raster-bins")" = 2 ] || fail 'early supervisor did not preserve raster bins'
fi
contains 'mount -t squashfs -o ro,loop' "$EVENTS"
contains 'umount' "$EVENTS"
contains '/tmp/argon-runtime.' "$CARD/environment"
contains 'mknod' "$EVENTS"
! grep -q insmod "$EVENTS" || fail 'already-loaded driver reloaded'
ACTIVE=1.0.0-beta.5; prepare beta-clean; unset ACTIVE; run_case
[ "$status" = 0 ] || fail 'beta launch failed'
contains 'launch 1.0.0-beta.5' "$EVENTS"
prepare existing-node; ln -s /dev/null "$CARD/dev/loop-control"; run_case
! grep -q 'mknod .*loop-control' "$EVENTS" || fail 'existing control node replaced'
prepare module; : > "$CARD/drivers"; run_case
if [ "$SUPERVISOR" = "$SCRIPT_DIR/argon-supervisor" ]; then
    ! grep -q insmod "$EVENTS" || fail 'early supervisor tried to load loop'
else
    contains "insmod $CARD/.argon/releases/1.2.4/.tmp_update/argon-miyoo-loop.ko max_loop=1" "$EVENTS"
fi
prepare update; : > "$CARD/argon.zip"; run_case
[ "$(head -1 "$EVENTS")" = 'helper update' ] || fail 'mount preceded update'
prepare manual; previous; : > "$CARD/.updates/rollback"; run_case
contains 'launch 1.2.3' "$EVENTS"
for outcome in active-fail wrong-marker; do
    prepare "$outcome"; previous; export FAKE_MOUNT=$outcome; run_case
    contains 'helper --rollback' "$EVENTS"
    contains 'launch 1.2.3' "$EVENTS"
    [ "$(cat "$CARD/.updates/active-version")" = 1.2.3 ] || fail 'fallback pointer unchanged'
done
prepare early; previous; export FAKE_LAUNCH=active-fail; run_case
[ "$(grep -c '^launch' "$EVENTS")" = 2 ] || fail 'early fallback missing'
contains 'launch 1.2.3' "$EVENTS"
prepare missing-binary; previous; rm "$CARD/.argon/releases/1.2.4/fixture/profiles/$PROFILE/argon"; run_case
contains 'launch 1.2.3' "$EVENTS"
prepare non-executable; previous; chmod 644 "$CARD/.argon/releases/1.2.4/fixture/profiles/$PROFILE/argon"; run_case
contains 'launch 1.2.3' "$EVENTS"
prepare update-failure; : > "$CARD/argon.zip"; export FAKE_HELPER=failure; run_case
contains 'launch 1.2.4' "$EVENTS"
prepare both; previous; export FAKE_LAUNCH=both-fail; run_case; shutdown_expected
prepare both-mount; previous; export FAKE_MOUNT=both-fail; run_case; shutdown_expected
for pointer in missing malformed identical; do
    prepare "$pointer"; export FAKE_MOUNT=active-fail
    case "$pointer" in
        malformed) printf bad > "$CARD/.updates/previous-version" ;;
        identical) printf '1.2.4\n' > "$CARD/.updates/previous-version" ;;
    esac
    run_case; shutdown_expected
done
prepare invalid-active; previous; printf bad > "$CARD/.updates/active-version"; run_case
contains 'launch 1.2.3' "$EVENTS"
prepare helper-fail; previous; export FAKE_HELPER=failure FAKE_LAUNCH=active-fail; run_case; shutdown_expected
prepare forced; export FAKE_POWEROFF=failure FAKE_MOUNT=both-fail; run_case; shutdown_expected
contains 'busybox poweroff -f' "$EVENTS"
prepare orderly; export FAKE_MOUNT=both-fail; run_case; shutdown_expected
! grep -q 'poweroff -f' "$EVENTS" || fail 'successful shutdown forced'
prepare timeout; previous; export FAKE_MOUNT=timeout
if [ "$SUPERVISOR" = "$SCRIPT_DIR/argon-supervisor" ]; then export ARGON_RUNTIME_COMMAND_SECONDS=2; fi
run_case; shutdown_expected
[ "$(grep -c '^mount' "$EVENTS")" = 2 ] || fail 'timed out mount retried'
[ "$(grep '^mount' "$EVENTS" | awk '{print $NF}' | sort -u | wc -l | tr -d ' ')" = 2 ] || fail 'mount directory reused'
prepare already; export FAKE_LAUNCH=already; run_case
[ "$status" = 75 ] || fail 'status 75 caused fallback'
prepare stable; export FAKE_LAUNCH=stable ARGON_STABLE_SECONDS=1; run_case
contains 'safe mode' "$CARD/log"
! grep -q 'poweroff\|rollback' "$EVENTS" || fail 'stable launch rolled back'
prepare signal; export FAKE_LAUNCH=wait STOP_AFTER_LAUNCH=1; run_case
unset STOP_AFTER_LAUNCH
[ "$status" = 143 ] || fail 'signal status lost'
contains 'umount' "$EVENTS"
prepare disabled; mkdir "$CARD/.config"; : > "$CARD/.config/argon-disable-autostart"; run_case
[ ! -s "$EVENTS" ] || fail 'disabled autostart mounted runtime'
prepare missing-loop
printf 'no loop driver\n' > "$ARGON_BLOCK_DRIVERS"
run_case
[ "$status" = 0 ] || fail 'late loop loading failed'
if [ "$SUPERVISOR" = "$SCRIPT_DIR/argon-supervisor" ]; then
    ! grep -q insmod "$EVENTS" || fail 'early supervisor performed a loop availability check'
else
    contains 'insmod' "$EVENTS"
fi
[ "$(grep -c '^launch' "$EVENTS")" = 1 ] || fail 'loop handling duplicated launcher'
if [ -n "${ARGON_TEST_COORDINATOR:-}" ]; then
    [ -f "$CARD/stock-ui-stopped" ] || fail 'stock update UI was not stopped'
fi

if [ "$SUPERVISOR" = "$SCRIPT_DIR/argon-supervisor" ]; then
    prepare reexec; : > "$CARD/argon.zip"; export FAKE_PUBLISH_SUPERVISOR=1; run_case
    [ "$status" = 0 ] || fail 'restart into published supervisor failed'
    contains 'published supervisor reexec=1' "$EVENTS"
    ! grep -q '^launch' "$EVENTS" || fail 'old supervisor launched after publishing a new one'
    prepare reexec-once; : > "$CARD/argon.zip"; export FAKE_PUBLISH_SUPERVISOR=1 ARGON_SUPERVISOR_REEXEC=1; run_case
    ! grep -q 'published supervisor' "$EVENTS" || fail 'supervisor restarted twice'
    contains 'launch 1.2.4' "$EVENTS"
    prepare reexec-failure; : > "$CARD/argon.zip"; export FAKE_PUBLISH_SUPERVISOR=1 FAKE_HELPER=failure; run_case
    ! grep -q 'published supervisor' "$EVENTS" || fail 'failed update restarted the supervisor'
    contains 'launch 1.2.4' "$EVENTS"
    prepare reexec-missing; : > "$CARD/argon.zip"; run_case
    contains 'launch 1.2.4' "$EVENTS"

    FLIP=$PROFILE
    BRICK=aarch64-gnu-glibc217
    BOTH_FORMAT="version = \"%s\"\nprofiles = [\"$FLIP\", \"$BRICK\"]\n"

    PROFILE=$BRICK; prepare brick-profile; export ARGON_PROFILE=$BRICK; : > "$CARD/argon.zip"; run_case
    [ "$status" = 0 ] || fail 'brick launch failed'
    [ "$(head -1 "$EVENTS")" = 'helper update' ] || fail 'brick update helper did not run first'
    [ "$(sed -n 1p "$CARD/helper-environment")" = "$CARD/boot/bootstrap/$BRICK/argon-update" ] || fail 'brick ran another helper'
    case "$(sed -n 2p "$CARD/helper-environment")" in *:/lib:/usr/lib) ;; *) fail 'brick helper library path' ;; esac
    contains 'launch 1.2.4' "$EVENTS"
    case "$(sed -n 2p "$CARD/environment")" in */profiles/$BRICK) ;; *) fail 'brick profile root' ;; esac
    case "$(sed -n 3p "$CARD/environment")" in */profiles/$BRICK/lib:/lib:/usr/lib) ;; *) fail 'brick launcher library path' ;; esac
    contains "profile=$BRICK" "$CARD/log"
    PROFILE=$FLIP

    for profile in "$FLIP" "$BRICK"; do
        PROFILE=$profile; MARKER_FORMAT=$BOTH_FORMAT; prepare "new-marker-$profile"; unset MARKER_FORMAT; export ARGON_PROFILE=$profile; run_case
        [ "$status" = 0 ] || fail "new marker refused for $profile"
        contains 'launch 1.2.4' "$EVENTS"
    done
    PROFILE=$FLIP

    prepare old-marker-own-profile; run_case
    [ "$status" = 0 ] || fail 'old marker refused for its own profile'
    contains 'launch 1.2.4' "$EVENTS"

    PROFILE=$BRICK; MARKER_FORMAT="version = \"%s\"\nprofile = \"$FLIP\"\n"; prepare old-marker-other-profile; unset MARKER_FORMAT
    export ARGON_PROFILE=$BRICK; run_case
    contains 'runtime marker mismatch: 1.2.4' "$CARD/log"
    ! grep -q '^launch' "$EVENTS" || fail 'brick launched a Flip-only image'
    PROFILE=$FLIP

    PROFILE=$BRICK; MARKER_FORMAT="version = \"%s\"\nprofiles = [\"$FLIP\", \"${BRICK}x\"]\n"; prepare marker-profile-substring; unset MARKER_FORMAT
    export ARGON_PROFILE=$BRICK; run_case
    contains 'runtime marker mismatch: 1.2.4' "$CARD/log"
    ! grep -q '^launch' "$EVENTS" || fail 'marker matched a longer profile id'
    PROFILE=$FLIP

    prepare unknown-profile; export ARGON_PROFILE=bogus; run_case
    contains 'fatal: unknown profile: bogus' "$CARD/log"
    contains 'busybox poweroff' "$EVENTS"
    ! grep -q '^launch\|^mount' "$EVENTS" || fail 'unknown profile launched'

    PROFILE=$BRICK; prepare brick-fallback-skips-flip-only-previous; previous; export ARGON_PROFILE=$BRICK FAKE_LAUNCH=active-fail
    printf '[flip]\nprofile = "%s"\n' "$FLIP" > "$CARD/.argon/releases/1.2.3/devices.toml"
    run_case
    ! grep -q 'helper --rollback' "$EVENTS" || fail 'brick rolled back to a Flip-only release'
    [ "$(cat "$CARD/.updates/active-version")" = 1.2.4 ] || fail 'active version changed'
    contains 'busybox poweroff' "$EVENTS"
    PROFILE=$FLIP

    PROFILE=$BRICK; prepare brick-fallback; previous; export ARGON_PROFILE=$BRICK FAKE_LAUNCH=active-fail; run_case
    contains 'helper --rollback' "$EVENTS"
    contains 'launch 1.2.3' "$EVENTS"
    PROFILE=$FLIP

    # Safe mode is per device: one device's crash loop must not stop the other autostarting.
    PROFILE=$BRICK; prepare brick-safe-mode; export ARGON_PROFILE=$BRICK FAKE_LAUNCH=stable ARGON_STABLE_SECONDS=1; run_case
    contains 'safe mode' "$CARD/log"
    [ -f "$CARD/.config/argon-disable-autostart-$BRICK" ] || fail 'brick safe mode marker missing'
    [ ! -e "$CARD/.config/argon-disable-autostart" ] || fail 'brick safe mode disabled the Flip'
    PROFILE=$FLIP

    prepare flip-ignores-brick-marker; mkdir "$CARD/.config"; : > "$CARD/.config/argon-disable-autostart-$BRICK"; run_case
    contains 'launch 1.2.4' "$EVENTS"

    PROFILE=$BRICK; prepare brick-ignores-flip-marker; mkdir "$CARD/.config"; : > "$CARD/.config/argon-disable-autostart"
    export ARGON_PROFILE=$BRICK; run_case
    contains 'launch 1.2.4' "$EVENTS"
    PROFILE=$FLIP

    PROFILE=$BRICK; prepare brick-marker; mkdir "$CARD/.config"; : > "$CARD/.config/argon-disable-autostart-$BRICK"
    export ARGON_PROFILE=$BRICK; run_case
    [ ! -s "$EVENTS" ] || fail 'brick marker did not disable brick autostart'
    PROFILE=$FLIP
fi

printf 'updater tests passed\n'

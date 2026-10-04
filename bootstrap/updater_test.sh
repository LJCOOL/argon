#!/bin/sh
set -u

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
UPDATER="$SCRIPT_DIR/updater"
PROFILE=armv7-neon-gnueabihf-glibc217
TEST_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/argon-updater-test.XXXXXX")

cleanup() {
    rm -rf "$TEST_ROOT"
}
trap cleanup EXIT HUP INT TERM

fail() {
    echo "updater test failed: $*" >&2
    exit 1
}

assert_equal() {
    expected=$1
    actual=$2
    [ "$expected" = "$actual" ] || fail "expected '$expected', got '$actual'"
}

assert_contains() {
    needle=$1
    file=$2
    grep -F "$needle" "$file" >/dev/null 2>&1 || fail "'$needle' missing from $file"
}

prepare_case() {
    case_name=$1
    case_root="$TEST_ROOT/$case_name"
    mkdir -p "$case_root/.argon/releases/1.2.3/common" "$case_root/.argon/releases/1.2.3/profiles/$PROFILE" "$case_root/.updates" "$case_root/.logs"
    printf '1.2.3\n' > "$case_root/.updates/active-version"
    fake_count="$case_root/count"
    fake_helper_marker="$case_root/helper-invoked"
    fake_signal="$case_root/signal"
    fake_log="$case_root/supervisor.log"
    fake_update_env="$case_root/update-env"
    : > "$fake_count"
    rm -f "$fake_helper_marker" "$fake_signal" "$fake_update_env"
}

write_fake() {
    cat > "$case_root/.argon/releases/1.2.3/profiles/$PROFILE/argon" <<'EOF'
#!/bin/sh
count=$(cat "$FAKE_COUNT" 2>/dev/null || echo 0)
count=$((count + 1))
echo "$count" > "$FAKE_COUNT"
case "${FAKE_MODE:-clean}" in
    clean)
        exit 0
        ;;
    already-running)
        exit 75
        ;;
    library)
        printf '%s\n' "$LD_LIBRARY_PATH" > "$FAKE_LIBRARY_PATH"
        exit 0
        ;;
    environment)
        printf '%s\n' "${ARGON_UPDATE_PENDING:-}" > "$FAKE_UPDATE_ENV"
        exit 0
        ;;
    fail)
        exit 1
        ;;
    wait)
        trap 'echo term > "$FAKE_SIGNAL"; exit 143' TERM INT HUP
        while :; do sleep 1; done
        ;;
    delayed-stop)
        trap 'sleep 2; echo term > "$FAKE_SIGNAL"; exit 143' TERM INT HUP
        while :; do sleep 1; done
        ;;
    launch-ignore)
        echo "$$" > "$FAKE_PID"
        trap ':' TERM INT HUP
        kill -TERM "$PPID"
        while :; do sleep 1; done
        ;;
    backoff-signal)
        parent_pid=$PPID
        (sleep 1; kill "-$FAKE_SIGNAL_NAME" "$parent_pid" 2>/dev/null || :) &
        exit 1
        ;;
esac
exit 2
EOF
    chmod 755 "$case_root/.argon/releases/1.2.3/profiles/$PROFILE/argon"
}

write_fake_helper() {
    mkdir -p "$case_root/.tmp_update"
    cat > "$case_root/.argon/releases/1.2.3/profiles/$PROFILE/argon-update" <<'EOF'
#!/bin/sh
: > "$FAKE_HELPER_MARKER"
if [ "${FAKE_HELPER_MODE:-}" = signal-parent ]; then
    parent_pid=$PPID
    echo "$$" > "$FAKE_HELPER_PID"
    (
        sleep 1
        kill -TERM "$parent_pid" 2>/dev/null || :
    ) &
    sleep "${FAKE_HELPER_DELAY:-3}"
    : > "$FAKE_HELPER_COMPLETE"
    exit 0
fi
if [ "${FAKE_HELPER_MODE:-}" = reject ]; then
    mkdir -p "$ARGON_ROOT/.updates/rejected"
    mv "$ARGON_ROOT/argon.zip" "$ARGON_ROOT/.updates/rejected/argon.zip"
    exit 0
fi
if [ "${FAKE_HELPER_CREATE_BINARY:-0}" -eq 1 ]; then
    cat > "$FAKE_BINARY" <<'ARGON_EOF'
#!/bin/sh
exit 0
ARGON_EOF
    chmod 755 "$FAKE_BINARY"
fi
exit "${FAKE_HELPER_STATUS:-0}"
EOF
    chmod 755 "$case_root/.argon/releases/1.2.3/profiles/$PROFILE/argon-update"
}

run_bounded() {
    "$@" > "$case_root/output" 2>&1 &
    process=$!
    ticks=0
    while kill -0 "$process" 2>/dev/null; do
        if [ "$ticks" -ge 5 ]; then
            kill -TERM "$process" 2>/dev/null || true
            wait "$process" 2>/dev/null || true
            return 124
        fi
        sleep 1
        ticks=$((ticks + 1))
    done
    wait "$process"
}

run_launch_bounded() {
    "$@" > "$case_root/output" 2>&1 &
    process=$!
    ticks=0
    while kill -0 "$process" 2>/dev/null; do
        if [ "$ticks" -ge 5 ]; then
            kill -KILL "$process" 2>/dev/null || true
            wait "$process" 2>/dev/null || true
            return 124
        fi
        sleep 1
        ticks=$((ticks + 1))
    done
    wait "$process"
}

test_missing_binary() {
    prepare_case missing
    if ARGON_ROOT="$case_root" ARGON_SUPERVISOR_LOG="$fake_log" run_bounded "$UPDATER"; then
        status=0
    else
        status=$?
    fi
    [ "$status" -ne 0 ] || fail "missing binary unexpectedly succeeded"
    assert_contains "not executable" "$fake_log"
}

test_non_regular_binary() {
    prepare_case non-regular
    mkdir "$case_root/.argon/releases/1.2.3/profiles/$PROFILE/argon"
    chmod 755 "$case_root/.argon/releases/1.2.3/profiles/$PROFILE/argon"
    if ARGON_ROOT="$case_root" ARGON_SUPERVISOR_LOG="$fake_log" ARGON_BACKOFFS=0 ARGON_SAFE_FAILURES=1 run_bounded "$UPDATER"; then
        status=0
    else
        status=$?
    fi
    [ "$status" -ne 0 ] || fail "non-regular binary unexpectedly succeeded"
    assert_contains "not executable" "$fake_log"
}

test_clean_exit() {
    prepare_case clean
    write_fake
    if ARGON_ROOT="$case_root" ARGON_SUPERVISOR_LOG="$fake_log" FAKE_COUNT="$fake_count" FAKE_SIGNAL="$fake_signal" FAKE_MODE=clean run_bounded "$UPDATER"; then
        status=0
    else
        status=$?
    fi
    assert_equal 0 "$status"
    assert_equal 1 "$(cat "$fake_count")"
    assert_contains "supervisor start: root=$case_root" "$fake_log"
    assert_contains "no update archive: $case_root/argon.zip" "$fake_log"
    assert_contains "starting Argon: path=$case_root/.argon/releases/1.2.3/profiles/$PROFILE/argon" "$fake_log"
    assert_contains "Argon started: pid=" "$fake_log"
    assert_contains "Argon exited: status=0 elapsed=" "$fake_log"
    assert_contains "exit 0" "$fake_log"
}

test_fixed_library_path() {
    prepare_case library
    write_fake
    fake_library_path="$case_root/library-path"
    if LD_LIBRARY_PATH=/tmp/inherited ARGON_ROOT="$case_root" ARGON_SUPERVISOR_LOG="$fake_log" FAKE_LIBRARY_PATH="$fake_library_path" FAKE_MODE=library run_bounded "$UPDATER"; then
        status=0
    else
        status=$?
    fi
    assert_equal 0 "$status"
    assert_equal "$case_root/.argon/releases/1.2.3/profiles/$PROFILE/lib:/lib:/config/lib:/customer/lib" "$(cat "$fake_library_path")"
}

test_marker_bypass() {
    prepare_case marker
    write_fake
    mkdir -p "$case_root/.config"
    : > "$case_root/.config/argon-disable-autostart"
    if ARGON_ROOT="$case_root" ARGON_SUPERVISOR_LOG="$fake_log" FAKE_COUNT="$fake_count" FAKE_SIGNAL="$fake_signal" FAKE_MODE=clean run_bounded "$UPDATER"; then
        status=0
    else
        status=$?
    fi
    assert_equal 0 "$status"
    assert_equal 0 "$(wc -c < "$fake_count" | tr -d ' ')"
    assert_contains "disabled by marker" "$fake_log"
}

test_safe_mode() {
    prepare_case safe
    write_fake
    if ARGON_ROOT="$case_root" ARGON_SUPERVISOR_LOG="$fake_log" ARGON_BACKOFFS="0 0" ARGON_STABLE_SECONDS=60 ARGON_SAFE_FAILURES=2 FAKE_COUNT="$fake_count" FAKE_SIGNAL="$fake_signal" FAKE_MODE=fail run_bounded "$UPDATER"; then
        status=0
    else
        status=$?
    fi
    assert_equal 0 "$status"
    assert_equal 2 "$(cat "$fake_count")"
    [ -f "$case_root/.config/argon-disable-autostart" ] || fail "safe-mode marker missing"
    assert_contains "safe mode" "$fake_log"
    assert_contains "backoff 0s" "$fake_log"
}

test_signal_forwarding() {
    prepare_case signal
    write_fake
    ARGON_ROOT="$case_root" ARGON_SUPERVISOR_LOG="$fake_log" ARGON_STOP_GRACE_SECONDS=1 FAKE_COUNT="$fake_count" FAKE_SIGNAL="$fake_signal" FAKE_MODE=wait "$UPDATER" > "$case_root/output" 2>&1 &
    supervisor=$!
    ticks=0
    while [ ! -s "$fake_count" ]; do
        [ "$ticks" -lt 5 ] || fail "fake Argon did not start"
        sleep 1
        ticks=$((ticks + 1))
    done
    kill -TERM "$supervisor"
    wait "$supervisor" 2>/dev/null || true
    [ -f "$fake_signal" ] || fail "supervisor did not forward TERM"
}

test_launch_window_signal() {
    prepare_case launch-window
    write_fake
    fake_pid="$case_root/pid"
    if ARGON_ROOT="$case_root" ARGON_SUPERVISOR_LOG="$fake_log" ARGON_STOP_GRACE_SECONDS=0 FAKE_COUNT="$fake_count" FAKE_PID="$fake_pid" FAKE_MODE=launch-ignore run_launch_bounded "$UPDATER"; then
        status=0
    else
        status=$?
    fi
    if [ -s "$fake_pid" ]; then
        kill -KILL "$(cat "$fake_pid")" 2>/dev/null || true
    fi
    assert_equal 143 "$status"
}

test_configured_stop_grace() {
    prepare_case configured-grace
    write_fake
    ARGON_ROOT="$case_root" ARGON_SUPERVISOR_LOG="$fake_log" ARGON_STOP_GRACE_SECONDS=3 FAKE_COUNT="$fake_count" FAKE_SIGNAL="$fake_signal" FAKE_MODE=delayed-stop "$UPDATER" > "$case_root/output" 2>&1 &
    supervisor=$!
    ticks=0
    while [ ! -s "$fake_count" ]; do
        [ "$ticks" -lt 5 ] || fail "fake Argon did not start"
        sleep 1
        ticks=$((ticks + 1))
    done
    kill -TERM "$supervisor"
    if wait "$supervisor"; then
        status=0
    else
        status=$?
    fi
    assert_equal 143 "$status"
    [ -f "$fake_signal" ] || fail "configured grace killed delayed cleanup"
}

run_backoff_signal_case() {
    signal=$1
    expected=$2
    case_name=$3
    prepare_case "$case_name"
    write_fake
    if ARGON_ROOT="$case_root" ARGON_SUPERVISOR_LOG="$fake_log" ARGON_BACKOFFS=3 ARGON_SAFE_FAILURES=2 FAKE_COUNT="$fake_count" FAKE_SIGNAL_NAME="$signal" FAKE_MODE=backoff-signal "$UPDATER" > "$case_root/output" 2>&1; then
        status=0
    else
        status=$?
    fi
    assert_equal "$expected" "$status"
}

test_signal_status_during_backoff() {
    run_backoff_signal_case INT 130 interrupt-backoff
    run_backoff_signal_case HUP 129 hup-backoff
}

test_helper_phase_signal_handling() {
    prepare_case helper-signal
    write_fake
    write_fake_helper
    : > "$case_root/argon.zip"
    fake_helper_pid="$case_root/helper-pid"
    fake_helper_complete="$case_root/helper-complete"
    ARGON_ROOT="$case_root" ARGON_SUPERVISOR_LOG="$fake_log" FAKE_COUNT="$fake_count" FAKE_HELPER_MARKER="$fake_helper_marker" FAKE_HELPER_PID="$fake_helper_pid" FAKE_HELPER_COMPLETE="$fake_helper_complete" FAKE_HELPER_MODE=signal-parent FAKE_HELPER_DELAY=3 FAKE_MODE=clean "$UPDATER" > "$case_root/output" 2>&1 &
    supervisor=$!
    ticks=0
    while [ ! -s "$fake_helper_pid" ]; do
        [ "$ticks" -lt 5 ] || fail "fake update helper did not start"
        sleep 1
        ticks=$((ticks + 1))
    done
    sleep 1
    kill -0 "$supervisor" 2>/dev/null || fail "supervisor exited during helper phase"
    if wait "$supervisor"; then
        status=0
    else
        status=$?
    fi
    if [ -s "$fake_helper_pid" ]; then
        kill -KILL "$(cat "$fake_helper_pid")" 2>/dev/null || true
    fi
    assert_equal 143 "$status"
    [ -f "$fake_helper_complete" ] || fail "helper cleanup did not complete"
    assert_equal 0 "$(wc -c < "$fake_count" | tr -d ' ')"
}

test_no_archive_skips_helper() {
    prepare_case no-archive
    write_fake
    write_fake_helper
    if ARGON_ROOT="$case_root" ARGON_SUPERVISOR_LOG="$fake_log" FAKE_COUNT="$fake_count" FAKE_HELPER_MARKER="$fake_helper_marker" FAKE_HELPER_STATUS=1 FAKE_MODE=clean run_bounded "$UPDATER"; then
        status=0
    else
        status=$?
    fi
    assert_equal 0 "$status"
    assert_equal 1 "$(cat "$fake_count")"
    [ ! -f "$fake_helper_marker" ] || fail "helper ran without an archive"
}

test_initial_install_runs_helper_before_binary_check() {
    prepare_case initial-install
    write_fake_helper
    : > "$case_root/argon.zip"
    if ARGON_ROOT="$case_root" ARGON_SUPERVISOR_LOG="$fake_log" FAKE_BINARY="$case_root/.argon/releases/1.2.3/profiles/$PROFILE/argon" FAKE_HELPER_MARKER="$fake_helper_marker" FAKE_HELPER_CREATE_BINARY=1 FAKE_HELPER_STATUS=0 run_bounded "$UPDATER"; then
        status=0
    else
        status=$?
    fi
    assert_equal 0 "$status"
    [ -f "$fake_helper_marker" ] || fail "initial install helper did not run"
    [ -x "$case_root/.argon/releases/1.2.3/profiles/$PROFILE/argon" ] || fail "initial install helper did not create Argon"
}

test_successful_update_starts_without_boot_check() {
    prepare_case update-success
    write_fake
    write_fake_helper
    : > "$case_root/argon.zip"
    if ARGON_ROOT="$case_root" ARGON_SUPERVISOR_LOG="$fake_log" FAKE_COUNT="$fake_count" FAKE_UPDATE_ENV="$fake_update_env" FAKE_HELPER_MARKER="$fake_helper_marker" FAKE_HELPER_STATUS=0 FAKE_MODE=environment run_bounded "$UPDATER"; then
        status=0
    else
        status=$?
    fi
    assert_equal 0 "$status"
    assert_equal 1 "$(cat "$fake_count")"
    assert_equal "" "$(cat "$fake_update_env")"
    [ ! -e "$case_root/.updates/boot-ok" ] || fail "unexpected boot marker"
}

test_rejected_update_keeps_existing_argon_bootable() {
    prepare_case rejected
    write_fake
    write_fake_helper
    : > "$case_root/argon.zip"
    if ARGON_ROOT="$case_root" ARGON_SUPERVISOR_LOG="$fake_log" FAKE_COUNT="$fake_count" FAKE_HELPER_MARKER="$fake_helper_marker" FAKE_HELPER_MODE=reject FAKE_MODE=clean run_bounded "$UPDATER"; then
        status=0
    else
        status=$?
    fi
    assert_equal 0 "$status"
    assert_equal 1 "$(cat "$fake_count")"
    [ -f "$fake_helper_marker" ] || fail "rejected update helper did not run"
    [ ! -f "$case_root/argon.zip" ] || fail "rejected archive remained active"
    [ -f "$case_root/.updates/rejected/argon.zip" ] || fail "rejected archive was not quarantined"
}

test_unrecoverable_update_holds_without_argon() {
    prepare_case unrecoverable
    write_fake_helper
    : > "$case_root/argon.zip"
    if ARGON_ROOT="$case_root" ARGON_SUPERVISOR_LOG="$fake_log" ARGON_STOP_GRACE_SECONDS=0 FAKE_BINARY="$case_root/.argon/releases/1.2.3/profiles/$PROFILE/argon" FAKE_HELPER_MARKER="$fake_helper_marker" FAKE_HELPER_STATUS=1 run_bounded "$UPDATER"; then
        status=0
    else
        status=$?
    fi
    assert_equal 124 "$status"
    [ -f "$fake_helper_marker" ] || fail "unrecoverable update helper did not run"
    assert_equal 0 "$(wc -c < "$fake_count" | tr -d ' ')"
}

test_unrecoverable_update_falls_back_to_argon() {
    prepare_case unrecoverable-existing
    write_fake
    write_fake_helper
    : > "$case_root/argon.zip"
    if ARGON_ROOT="$case_root" ARGON_SUPERVISOR_LOG="$fake_log" ARGON_STOP_GRACE_SECONDS=0 FAKE_COUNT="$fake_count" FAKE_UPDATE_ENV="$fake_update_env" FAKE_BINARY="$case_root/.argon/releases/1.2.3/profiles/$PROFILE/argon" FAKE_HELPER_MARKER="$fake_helper_marker" FAKE_HELPER_STATUS=1 FAKE_MODE=environment run_bounded "$UPDATER"; then
        status=0
    else
        status=$?
    fi
    assert_equal 124 "$status"
    assert_equal 1 "$(cat "$fake_count")"
    assert_equal "" "$(cat "$fake_update_env")"
    [ -d "$case_root/.tmp_update" ] || fail "failed update released bootstrap cleanup"
}

test_unknown_update_status_falls_back_to_argon() {
    prepare_case unknown-status
    write_fake
    write_fake_helper
    : > "$case_root/argon.zip"
    if ARGON_ROOT="$case_root" ARGON_SUPERVISOR_LOG="$fake_log" ARGON_STOP_GRACE_SECONDS=0 FAKE_COUNT="$fake_count" FAKE_UPDATE_ENV="$fake_update_env" FAKE_BINARY="$case_root/.argon/releases/1.2.3/profiles/$PROFILE/argon" FAKE_HELPER_MARKER="$fake_helper_marker" FAKE_HELPER_STATUS=99 FAKE_MODE=environment run_bounded "$UPDATER"; then
        status=0
    else
        status=$?
    fi
    assert_equal 124 "$status"
    assert_equal 1 "$(cat "$fake_count")"
    assert_equal "" "$(cat "$fake_update_env")"
}

test_failed_update_holds_after_argon_reports_already_running() {
    prepare_case already-running
    write_fake
    write_fake_helper
    : > "$case_root/argon.zip"
    if ARGON_ROOT="$case_root" ARGON_SUPERVISOR_LOG="$fake_log" ARGON_STOP_GRACE_SECONDS=0 FAKE_COUNT="$fake_count" FAKE_BINARY="$case_root/.argon/releases/1.2.3/profiles/$PROFILE/argon" FAKE_HELPER_MARKER="$fake_helper_marker" FAKE_HELPER_STATUS=1 FAKE_MODE=already-running run_bounded "$UPDATER"; then
        status=0
    else
        status=$?
    fi
    assert_equal 124 "$status"
    assert_equal 1 "$(cat "$fake_count")"
}

test_failed_update_holds_when_safe_mode_marker_cannot_be_created() {
    prepare_case marker-failure
    write_fake
    write_fake_helper
    : > "$case_root/argon.zip"
    : > "$case_root/.config"
    if ARGON_ROOT="$case_root" ARGON_SUPERVISOR_LOG="$fake_log" ARGON_BACKOFFS=0 ARGON_SAFE_FAILURES=1 ARGON_STOP_GRACE_SECONDS=0 FAKE_COUNT="$fake_count" FAKE_BINARY="$case_root/.argon/releases/1.2.3/profiles/$PROFILE/argon" FAKE_HELPER_MARKER="$fake_helper_marker" FAKE_HELPER_STATUS=1 FAKE_MODE=fail run_bounded "$UPDATER"; then
        status=0
    else
        status=$?
    fi
    assert_equal 124 "$status"
    assert_equal 1 "$(cat "$fake_count")"
}

test_no_archive_skips_helper
test_initial_install_runs_helper_before_binary_check
test_successful_update_starts_without_boot_check
test_rejected_update_keeps_existing_argon_bootable
test_unrecoverable_update_holds_without_argon
test_unrecoverable_update_falls_back_to_argon
test_unknown_update_status_falls_back_to_argon
test_failed_update_holds_after_argon_reports_already_running
test_failed_update_holds_when_safe_mode_marker_cannot_be_created
test_missing_binary
test_non_regular_binary
test_clean_exit
test_fixed_library_path
test_marker_bypass
test_safe_mode
test_signal_forwarding
test_launch_window_signal
test_configured_stop_grace
test_signal_status_during_backoff
test_helper_phase_signal_handling
echo "updater tests passed"

#!/bin/sh
set -eu
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
START=$SCRIPT_DIR/argon-xu-start
SUPERVISOR=$SCRIPT_DIR/argon-supervisor
TMP=$(mktemp -d /tmp/argon-xu-start-test.XXXXXX)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { printf 'FAIL: %s\n' "$*" >&2; cat "${LOG:-/dev/null}" "${EVENTS:-/dev/null}" >&2 2>/dev/null || :; exit 1; }
contains() { grep -F -- "$1" "$2" > /dev/null || fail "$1 missing from $2"; }
# Fails unless the first line matching $1 comes before the first line matching $2 in $3.
before() {
    a=$(grep -n -F -- "$1" "$3" | head -1 | cut -d: -f1)
    b=$(grep -n -F -- "$2" "$3" | head -1 | cut -d: -f1)
    [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ] || fail "$1 not before $2 in $3"
}

[ -f "$START" ] || fail "argon-xu-start missing"

prepare() {
    CARD=$TMP/$1
    export ARGON_ROOT=$CARD/sd ARGON_HOOK_PATH=$CARD/bin:$PATH EVENTS=$CARD/events FAKE_SUPERVISOR_STATUS=0
    LOG=$ARGON_ROOT/.logs/argon-xu-boot.log
    mkdir -p "$CARD/bin" "$ARGON_ROOT/boot"
    : > "$EVENTS"
    cat > "$ARGON_ROOT/boot/argon-supervisor" <<'INNER'
printf 'supervisor ARGON_PROFILE=%s ARGON_ROOT=%s\n' "${ARGON_PROFILE:-}" "${ARGON_ROOT:-}" >> "$EVENTS"
exit "$FAKE_SUPERVISOR_STATUS"
INNER
    # poweroff is PID 1's last act; record it, then end the script that would otherwise wait forever.
    cat > "$CARD/bin/poweroff" <<'INNER'
#!/bin/sh
printf 'poweroff %s\n' "$*" >> "$EVENTS"
kill -KILL "$PPID"
INNER
    cat > "$CARD/bin/sync" <<'INNER'
#!/bin/sh
printf 'sync\n' >> "$EVENTS"
INNER
    # Records the pause before poweroff instead of waiting.
    cat > "$CARD/bin/sleep" <<'INNER'
#!/bin/sh
printf 'sleep %s\n' "$*" >> "$EVENTS"
INNER
    cat > "$CARD/bin/uname" <<'INNER'
#!/bin/sh
[ "$*" = -r ] && echo 4.4.189
INNER
    cat > "$CARD/bin/insmod" <<'INNER'
#!/bin/sh
printf 'insmod %s\n' "$*" >> "$EVENTS"
exit "${FAKE_INSMOD_STATUS:-0}"
INNER
    chmod 755 "$CARD/bin/poweroff" "$CARD/bin/sync" "$CARD/bin/sleep" "$CARD/bin/uname" "$CARD/bin/insmod"
}

# Runs the start script with a 30-second watchdog and records its exit status.
run_start() {
    PATH="$ARGON_HOOK_PATH" sh "$START" > "$CARD/output" 2>&1 &
    pid=$!
    (/bin/sleep 30; kill -KILL "$pid") </dev/null >/dev/null 2>&1 &
    dog=$!
    status=0
    { wait "$pid"; } 2>/dev/null || status=$?
    kill "$dog" 2>/dev/null || :
    wait "$dog" 2>/dev/null || :
    grep -q '^poweroff -f$' "$EVENTS" || fail "start script never powered off: $CARD"
}

prepare start-ok
run_start
contains "supervisor ARGON_PROFILE=aarch64-a35-gnu-glibc217 ARGON_ROOT=$ARGON_ROOT" "$EVENTS"
contains 'start uptime=' "$LOG"
contains 'supervisor-exit status=0' "$LOG"
before 'supervisor ' 'sync' "$EVENTS"
before 'sync' 'poweroff -f' "$EVENTS"
before 'sleep 3' 'poweroff -f' "$EVENTS"
contains 'poweroff' "$LOG"
contains 'argon-xu-start: poweroff' "$CARD/output"

# Stock ships the volume-button driver as a module, so it must load before Argon reads input.
contains 'insmod /usr/lib/kernel-overlays/base/lib/modules/4.4.189/kernel/drivers/input/keyboard/gpio_keys.ko' "$EVENTS"
before 'insmod ' 'supervisor ' "$EVENTS"
contains 'volume-keys status=0' "$LOG"

# A missing or rejected module costs only the volume buttons.
prepare start-volume-keys-fail
export FAKE_INSMOD_STATUS=1
run_start
contains 'volume-keys status=1' "$LOG"
contains 'supervisor ARGON_PROFILE=' "$EVENTS"
unset FAKE_INSMOD_STATUS

prepare start-supervisor-fails
export FAKE_SUPERVISOR_STATUS=3
run_start
contains 'supervisor-exit status=3' "$LOG"
before 'supervisor ' 'poweroff -f' "$EVENTS"
export FAKE_SUPERVISOR_STATUS=0

prepare start-supervisor-missing
rm "$ARGON_ROOT/boot/argon-supervisor"
run_start
contains 'supervisor-missing' "$LOG"
! grep -q '^supervisor ' "$EVENTS" || fail 'missing supervisor ran'

# The probe runs once, before the supervisor, while its log is absent.
prepare start-probe
mkdir -p "$ARGON_ROOT/boot/xu"
cat > "$ARGON_ROOT/boot/xu/argon-xu-probe.sh" <<'INNER'
printf 'probe log=%s\n' "$ARGON_PROBE_LOG" >> "$EVENTS"
printf 'probed\n' > "$ARGON_PROBE_LOG"
INNER
run_start
contains "probe log=$ARGON_ROOT/.logs/xu-probe.txt" "$EVENTS"
before 'probe log=' 'supervisor ' "$EVENTS"
contains 'probe-exit status=0' "$LOG"
: > "$EVENTS"
run_start
! grep -q '^probe ' "$EVENTS" || fail 'probe ran again with its log present'
contains 'supervisor ARGON_PROFILE=' "$EVENTS"

# The real supervisor must know the XU profile. It finds no release on an empty card and
# powers off through a fake busybox, which keeps the host untouched.
prepare real-supervisor
cat > "$CARD/bin/busybox" <<'INNER'
#!/bin/sh
printf 'busybox %s\n' "$*" >> "$EVENTS"
INNER
chmod 755 "$CARD/bin/busybox"
(
    export ARGON_PROFILE=aarch64-a35-gnu-glibc217 PATH="$ARGON_HOOK_PATH"
    # The supervisor holds in its poweroff loop; stop it once it has logged.
    sh "$SUPERVISOR" > "$CARD/supervisor-output" 2>&1 &
    sp=$!
    tries=50
    while [ "$tries" -gt 0 ] && ! grep -q 'powering off' "$ARGON_ROOT/.logs/argon-supervisor.log" 2>/dev/null; do
        /bin/sleep 0.1; tries=$((tries - 1))
    done
    kill -TERM "$sp" 2>/dev/null || :
    wait "$sp" 2>/dev/null || :
)
SLOG=$ARGON_ROOT/.logs/argon-supervisor.log
contains 'profile=aarch64-a35-gnu-glibc217' "$SLOG"
! grep -q 'unknown profile' "$SLOG" || fail 'supervisor rejected the XU profile'

printf 'xu start tests passed\n'

#!/bin/sh
set -eu
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
HOOK=$SCRIPT_DIR/argon-brick-hook
TMP=$(mktemp -d /tmp/argon-brick-hook-test.XXXXXX)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { printf 'FAIL: %s\n' "$*" >&2; cat "${LOG:-/dev/null}" "${EVENTS:-/dev/null}" >&2 2>/dev/null || :; exit 1; }
contains() { grep -F -- "$1" "$2" > /dev/null || fail "$1 missing from $2"; }
# Fails unless the first line matching $1 comes before the first line matching $2 in $3.
before() {
    a=$(grep -n -F -- "$1" "$3" | head -1 | cut -d: -f1)
    b=$(grep -n -F -- "$2" "$3" | head -1 | cut -d: -f1)
    [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ] || fail "$1 not before $2 in $3"
}

[ -f "$HOOK" ] || fail "argon-brick-hook missing"

prepare() {
    CARD=$TMP/$1
    export ARGON_ROOT=$CARD/sd ARGON_PROC=$CARD/proc ARGON_TRIMUI_BIN=$CARD/trimui/bin
    export ARGON_TRIMUI_LIB=$CARD/trimui/lib ARGON_TMP=$CARD/tmp ARGON_INPUTD_WAIT=2
    export ARGON_SYS=$CARD/sys ARGON_WIFI_WAIT=2
    export ARGON_HOOK_PATH=$CARD/bin:$PATH EVENTS=$CARD/events FAKE_SUPERVISOR_STATUS=0
    LOG=$ARGON_ROOT/.logs/argon-brick-boot.log
    mkdir -p "$CARD/bin" "$ARGON_ROOT/boot" "$ARGON_PROC/bus/input" "$ARGON_TRIMUI_BIN" "$ARGON_TRIMUI_LIB" "$ARGON_TMP"
    : > "$EVENTS"
    : > "$ARGON_PROC/bus/input/devices"
    printf 'Hardware\t: sun50iw10\nhwserial\t: TG3040a1b2c3\n' > "$ARGON_PROC/cpuinfo"
    printf '6.57 20.10\n' > "$ARGON_PROC/uptime"
    cat > "$ARGON_TRIMUI_BIN/trimui_inputd" <<'INNER'
#!/bin/sh
printf 'inputd LD_LIBRARY_PATH=%s\n' "$LD_LIBRARY_PATH" >> "$EVENTS"
printf 'N: Name="TRIMUI Player1"\n' >> "$ARGON_PROC/bus/input/devices"
INNER
    chmod 755 "$ARGON_TRIMUI_BIN/trimui_inputd"
    cat > "$ARGON_ROOT/boot/argon-supervisor" <<'INNER'
printf 'supervisor ARGON_PROFILE=%s ARGON_ROOT=%s PATH=%s\n' "${ARGON_PROFILE:-}" "${ARGON_ROOT:-}" "$PATH" >> "$EVENTS"
exit "$FAKE_SUPERVISOR_STATUS"
INNER
    # The hook's endless wait is the only `sleep 60`; record it, then end the hook it blocks.
    cat > "$CARD/bin/sleep" <<'INNER'
#!/bin/sh
if [ "$1" = 60 ]; then
    printf 'blocked\n' >> "$EVENTS"
    kill -KILL "$PPID"
    exit 0
fi
exec /bin/sleep "$@"
INNER
    chmod 755 "$CARD/bin/sleep"
    cat > "$CARD/bin/mount" <<'INNER'
#!/bin/sh
printf 'mount %s\n' "$*" >> "$EVENTS"
exit "${FAKE_MOUNT_STATUS:-0}"
INNER
    chmod 755 "$CARD/bin/mount"
}

# Runs the hook with a 30-second watchdog and records its exit status.
run_hook() {
    PATH="$ARGON_HOOK_PATH" sh "$HOOK" > "$CARD/output" 2>&1 &
    pid=$!
    (/bin/sleep 30; kill -KILL "$pid") </dev/null >/dev/null 2>&1 &
    dog=$!
    status=0
    { wait "$pid"; } 2>/dev/null || status=$?
    kill "$dog" 2>/dev/null || :
    wait "$dog" 2>/dev/null || :
    [ "$status" != 137 ] || grep -q '^blocked$' "$EVENTS" || fail "hook hung: $CARD"
}

prepare hook-not-brick
printf 'Hardware\t: sun50iw10\nhwserial\t: TG5040a1b2c3\n' > "$ARGON_PROC/cpuinfo"
run_hook
[ "$status" = 0 ] || fail 'non-Brick hook did not return to stock'
[ ! -s "$EVENTS" ] || fail 'non-Brick hook started something'

prepare hook-brick
run_hook
[ -d "$ARGON_TMP/trimui_inputd" ] || fail 'inputd directory missing'
contains "inputd LD_LIBRARY_PATH=$ARGON_TRIMUI_LIB" "$EVENTS"
before 'inputd ' 'supervisor ' "$EVENTS"
contains "supervisor ARGON_PROFILE=aarch64-gnu-glibc217 ARGON_ROOT=$ARGON_ROOT PATH=$ARGON_HOOK_PATH" "$EVENTS"
contains 'hook-entry uptime=6.57' "$LOG"
contains 'inputd-ready' "$LOG"
contains 'blocked' "$EVENTS"
# Stock mounts the card `sync`, which makes every write wait on the card; Argon fsyncs what must persist.
contains "mount -o remount,async $ARGON_ROOT" "$EVENTS"
before 'mount -o remount,async' 'supervisor ' "$EVENTS"
contains 'sd-async' "$LOG"

prepare hook-remount-fails
export FAKE_MOUNT_STATUS=1
run_hook
contains 'sd-async-failed' "$LOG"
contains 'supervisor ARGON_PROFILE=aarch64-gnu-glibc217' "$EVENTS"
unset FAKE_MOUNT_STATUS

for supervisor_status in 0 1; do
    prepare "hook-blocks-after-supervisor-exit-$supervisor_status"
    export FAKE_SUPERVISOR_STATUS=$supervisor_status
    run_hook
    [ "$status" = 137 ] || fail "hook returned after supervisor exit $supervisor_status"
    before 'supervisor ' 'blocked' "$EVENTS"
    contains "supervisor-exit status=$supervisor_status" "$LOG"
done

# Stock rc.d brings Wi-Fi up beside the hook; an up wlan0 stops the Brick suspending.
prepare hook-wifi-off
mkdir -p "$ARGON_SYS/class/net/wlan0"
printf '0x1003\n' > "$ARGON_SYS/class/net/wlan0/flags"
: > "$CARD/wpa-running"
cat > "$CARD/bin/pidof" <<'INNER'
#!/bin/sh
[ "$1" = wpa_supplicant ] && [ -f "$CARD/wpa-running" ]
INNER
cat > "$CARD/bin/killall" <<'INNER'
#!/bin/sh
printf 'killall %s\n' "$*" >> "$EVENTS"
rm -f "$CARD/wpa-running"
INNER
cat > "$CARD/bin/ifconfig" <<'INNER'
#!/bin/sh
printf 'ifconfig %s\n' "$*" >> "$EVENTS"
printf '0x1002\n' > "$ARGON_SYS/class/net/wlan0/flags"
INNER
chmod 755 "$CARD/bin/pidof" "$CARD/bin/killall" "$CARD/bin/ifconfig"
export CARD
run_hook
tries=40
while [ "$tries" -gt 0 ] && ! grep -q '^ifconfig' "$EVENTS"; do /bin/sleep 0.1; tries=$((tries - 1)); done
contains 'killall wpa_supplicant' "$EVENTS"
contains 'ifconfig wlan0 down' "$EVENTS"
[ "$(grep -c '^ifconfig' "$EVENTS")" = 1 ] || fail 'wlan0 taken down more than once'
contains 'wifi-off wlan0' "$LOG"

# The PMIC's charger and battery wake the Brick by themselves; only the power key should.
prepare hook-pmic-wake-off
for supply in axp2202-battery axp2202-usb; do
    mkdir -p "$ARGON_SYS/class/power_supply/$supply/power"
    printf 'enabled\n' > "$ARGON_SYS/class/power_supply/$supply/power/wakeup"
done
run_hook
for supply in axp2202-battery axp2202-usb; do
    [ "$(cat "$ARGON_SYS/class/power_supply/$supply/power/wakeup")" = disabled ] || fail "$supply still wakes the device"
    contains "wake-off $supply" "$LOG"
done

prepare hook-inputd-missing
rm "$ARGON_TRIMUI_BIN/trimui_inputd"
run_hook
contains 'inputd-missing' "$LOG"
contains 'supervisor ARGON_PROFILE=aarch64-gnu-glibc217' "$EVENTS"

prepare hook-supervisor-missing
rm "$ARGON_ROOT/boot/argon-supervisor"
run_hook
[ "$status" = 0 ] || fail 'hook without a supervisor did not return to stock'
contains 'supervisor-missing' "$LOG"
[ ! -s "$EVENTS" ] || fail 'hook without a supervisor started something'

printf 'brick hook tests passed\n'

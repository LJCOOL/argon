#!/bin/sh
set -eu
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
HOOK=$SCRIPT_DIR/xu/post-sysroot.sh
TMP=$(mktemp -d /tmp/argon-xu-hook-test.XXXXXX)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { printf 'FAIL: %s\n' "$*" >&2; cat "${EVENTS:-/dev/null}" >&2 2>/dev/null || :; exit 1; }
contains() { grep -F -- "$1" "$2" > /dev/null || fail "$1 missing from $2"; }
absent() { ! grep -F -- "$1" "$2" > /dev/null || fail "$1 unexpectedly in $2"; }

[ -f "$HOOK" ] || fail "post-sysroot.sh missing"

# $1 name, $2 1 when the device node exists, $3 mount stub mode: card, plain, fail
prepare() {
    unset NOINIT NOEXEC NOSTART UMOUNTFAIL APPEAR CHECKRC WHOLESLEEP NOUSLEEP
    CARD=$TMP/$1
    EVENTS=$CARD/events
    mkdir -p "$CARD/bin" "$CARD/root/dev"
    : > "$EVENTS"; : > "$CARD/sleeps"; : > "$CARD/usleeps"
    [ "$2" = 1 ] && : > "$CARD/root/dev/mmcblk1p1"
    cat > "$CARD/bin/mount" <<STUB
#!/bin/sh
echo mount >> "$EVENTS"
case "$3" in
    fail) exit 1 ;;
    card)
        mkdir -p "$CARD/root/argon-tf2/boot"
        : > "$CARD/root/argon-tf2/boot/argon-supervisor"
        [ -n "\$NOSTART" ] || : > "$CARD/root/argon-tf2/boot/argon-xu-start"
        if [ -z "\$NOINIT" ]; then
            printf '#!/bin/sh\n[ "\$1" = --check ] && exit \$CHECKRC\necho "init \$1" >> "$EVENTS"\n' > "$CARD/root/argon-tf2/boot/argon-xu-init"
            [ -n "\$NOEXEC" ] || chmod +x "$CARD/root/argon-tf2/boot/argon-xu-init"
        fi ;;
    plain) mkdir -p "$CARD/root/argon-tf2/boot" ;;
esac
STUB
    cat > "$CARD/bin/umount" <<STUB
#!/bin/sh
echo "umount \$*" >> "$EVENTS"
if [ -n "\$UMOUNTFAIL" ] && [ "\$1" != -l ]; then exit 1; fi
rm -rf "$CARD/root/argon-tf2/boot"
exit 0
STUB
    cat > "$CARD/bin/sleep" <<STUB
#!/bin/sh
# WHOLESLEEP: a BusyBox built without fractional sleep, as in the stock initramfs.
if [ -n "\$WHOLESLEEP" ]; then
    case "\$1" in *.*) echo "sleep: invalid number '\$1'" >&2; exit 1 ;; esac
fi
echo "\$1" >> "$CARD/sleeps"
n=\$(wc -l < "$CARD/sleeps" | tr -d ' ')
[ -n "\$APPEAR" ] && [ "\$n" -ge "\$APPEAR" ] && : > "$CARD/root/dev/mmcblk1p1"
exit 0
STUB
    cat > "$CARD/bin/usleep" <<STUB
#!/bin/sh
[ -z "\$NOUSLEEP" ] || { echo "usleep: not found" >&2; exit 127; }
echo "\$1" >> "$CARD/usleeps"
STUB
    chmod +x "$CARD/bin/mount" "$CARD/bin/umount" "$CARD/bin/sleep" "$CARD/bin/usleep"
}

run_hook() {
    PATH=$CARD/bin:$PATH ARGON_HOOK_PREFIX=$CARD/root ARGON_HOOK_DEVTEST=-e \
        sh -c ". '$HOOK'; echo stock-continues; echo leak=\$(set | grep -c '^argon_')" > "$CARD/out" 2>&1 || fail "shell failed: $(cat "$CARD/out")"
}

# Return paths: stock continues, no argon_* variable leaks, /argon-tf2 is gone.
returned() {
    contains stock-continues "$CARD/out"
    contains "leak=0" "$CARD/out"
    [ ! -e "$CARD/root/argon-tf2" ] || fail "/argon-tf2 left behind"
}

prepare card 1 card
CHECKRC=0 run_hook
contains "init --hook" "$EVENTS"
absent stock-continues "$CARD/out"
absent umount "$EVENTS"

prepare badinit 1 card
CHECKRC=1 run_hook
contains umount "$EVENTS"; absent "init --hook" "$EVENTS"
returned

prepare nostart 1 card
NOSTART=1 CHECKRC=0 run_hook
contains umount "$EVENTS"; absent "init --hook" "$EVENTS"
returned

prepare plain 1 plain
run_hook
contains mount "$EVENTS"; contains umount "$EVENTS"; absent "init --hook" "$EVENTS"
returned

prepare nocard 0 card
run_hook
[ "$(wc -l < "$CARD/sleeps" | tr -d ' ')" = 40 ] || fail "expected 40 polls"
absent mount "$EVENTS"; returned

prepare mountfail 1 fail
run_hook
contains mount "$EVENTS"; absent umount "$EVENTS"; absent "init --hook" "$EVENTS"
returned

prepare noinit 1 card
NOINIT=1 CHECKRC=0 run_hook
contains umount "$EVENTS"; absent "init --hook" "$EVENTS"
returned

prepare noexec 1 card
NOEXEC=1 CHECKRC=0 run_hook
contains umount "$EVENTS"; absent "init --hook" "$EVENTS"
returned

# umount failure falls back to a lazy unmount and never exits
prepare umountfail 1 card
UMOUNTFAIL=1 CHECKRC=1 run_hook
contains "umount -l" "$EVENTS"
returned

# device appears after a few polls
prepare late 0 card
APPEAR=5 CHECKRC=0 run_hook
contains "init --hook" "$EVENTS"
absent stock-continues "$CARD/out"
[ "$(wc -l < "$CARD/sleeps" | tr -d ' ')" = 5 ] || fail "expected 5 polls"

# without fractional sleep the wait still lasts two seconds and prints nothing
prepare usleep 0 card
export WHOLESLEEP=1
run_hook
absent "invalid number" "$CARD/out"
[ "$(grep -c '^50000$' "$CARD/usleeps")" = 40 ] || fail "expected 40 usleep polls"
[ ! -s "$CARD/sleeps" ] || fail "whole-second sleep used although usleep works"
absent mount "$EVENTS"; returned

prepare wholesleep 0 card
export WHOLESLEEP=1 NOUSLEEP=1
run_hook
absent "invalid number" "$CARD/out"; absent "not found" "$CARD/out"
[ "$(grep -c '^1$' "$CARD/sleeps")" = 2 ] || fail "expected 2 one-second polls"
absent mount "$EVENTS"; returned

prepare wholelate 0 card
export WHOLESLEEP=1 NOUSLEEP=1
APPEAR=1 CHECKRC=0 run_hook
contains "init --hook" "$EVENTS"
absent stock-continues "$CARD/out"

# the test seam is ignored without a prefix: production tests with -b
prepare noprefix 1 card
PATH=$CARD/bin:$PATH ARGON_HOOK_DEVTEST=-e sh -c ". '$HOOK'; echo \"t=\$argon_t\"" > "$CARD/out" 2>&1 || :
absent "t=-e" "$CARD/out"

[ "$(head -1 "$HOOK")" = "# argon-xu-hook v1" ] || fail "first line is not the marker"
! grep -v '^[[:space:]]*#' "$HOOK" | grep -wE 'exit|set -e' > /dev/null || fail "hook uses exit or set -e"
echo "xu hook tests passed"

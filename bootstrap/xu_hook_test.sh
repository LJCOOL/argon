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
    CARD=$TMP/$1
    EVENTS=$CARD/events
    mkdir -p "$CARD/bin" "$CARD/root/dev"
    : > "$EVENTS"; : > "$CARD/sleeps"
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
        printf '#!/bin/sh\n[ "\$1" = --check ] && exit \$CHECKRC\necho "init \$1" >> "$EVENTS"\n' > "$CARD/root/argon-tf2/boot/argon-xu-init"
        chmod +x "$CARD/root/argon-tf2/boot/argon-xu-init" ;;
    plain) mkdir -p "$CARD/root/argon-tf2/boot" ;;
esac
STUB
    printf '#!/bin/sh\necho umount >> "%s"\n' "$EVENTS" > "$CARD/bin/umount"
    printf '#!/bin/sh\necho x >> "%s"\n' "$CARD/sleeps" > "$CARD/bin/sleep"
    chmod +x "$CARD/bin/mount" "$CARD/bin/umount" "$CARD/bin/sleep"
}

run_hook() {
    PATH=$CARD/bin:$PATH ARGON_HOOK_PREFIX=$CARD/root ARGON_HOOK_DEVTEST=-e \
        sh -c ". '$HOOK'; echo stock-continues" > "$CARD/out" 2>&1 || fail "shell failed: $(cat "$CARD/out")"
}

prepare card 1 card
CHECKRC=0 run_hook
contains "init --hook" "$EVENTS"
absent stock-continues "$CARD/out"
absent umount "$EVENTS"

prepare badinit 1 card
CHECKRC=1 run_hook
contains umount "$EVENTS"; absent init "$EVENTS"
contains stock-continues "$CARD/out"

prepare nostart 1 card
NOSTART=1 CHECKRC=0 run_hook
contains umount "$EVENTS"; absent init "$EVENTS"
contains stock-continues "$CARD/out"

prepare plain 1 plain
run_hook
contains mount "$EVENTS"; contains umount "$EVENTS"; absent init "$EVENTS"
contains stock-continues "$CARD/out"

prepare nocard 0 card
run_hook
[ "$(wc -l < "$CARD/sleeps" | tr -d ' ')" = 40 ] || fail "expected 40 polls"
absent mount "$EVENTS"; contains stock-continues "$CARD/out"

prepare mountfail 1 fail
run_hook
contains mount "$EVENTS"; absent umount "$EVENTS"; absent init "$EVENTS"
contains stock-continues "$CARD/out"

[ "$(head -1 "$HOOK")" = "# argon-xu-hook v1" ] || fail "first line is not the marker"
! grep -E '^[[:space:]]*(exit|set -e)' "$HOOK" > /dev/null || fail "hook uses exit or set -e"
echo "xu hook tests passed"

#!/bin/sh
set -eu
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
INSTALL=$SCRIPT_DIR/xu/Install\ Argon.sh
SRC=$SCRIPT_DIR/xu/post-sysroot.sh
TMP=$(mktemp -d /tmp/argon-xu-install-test.XXXXXX)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { printf 'FAIL: %s\n' "$*" >&2; cat "${EVENTS:-/dev/null}" >&2 2>/dev/null || :; exit 1; }
contains() { grep -F -- "$1" "$2" > /dev/null || fail "$1 missing from $2"; }
absent() { ! grep -F -- "$1" "$2" > /dev/null || fail "$1 unexpectedly in $2"; }

[ -f "$INSTALL" ] || fail "Install Argon.sh missing"

# $1 name, $2 hook source present (1/0), $3 existing flash hook: none, argon, foreign,
# $4 failing stub: none, rw, cp, term (cp delivers SIGTERM to the installer)
prepare() {
    CARD=$TMP/$1
    EVENTS=$CARD/events
    P=$CARD/root
    mkdir -p "$CARD/bin" "$P/flash" "$P/storage/TF2/boot/xu"
    : > "$EVENTS"
    : > "$P/flash/KERNEL"; : > "$P/flash/SYSTEM"
    [ "$2" = 1 ] && cp "$SRC" "$P/storage/TF2/boot/xu/post-sysroot.sh"
    case "$3" in
        argonv2) printf '# argon-xu-hook v2\nnewer\n' > "$P/flash/post-sysroot.sh" ;;
        argon) printf '# argon-xu-hook v1\nold\n' > "$P/flash/post-sysroot.sh" ;;
        foreign) printf 'echo other\n' > "$P/flash/post-sysroot.sh" ;;
    esac
    cat > "$CARD/bin/mount" <<STUB
#!/bin/sh
echo "mount \$*" >> "$EVENTS"
[ "$4" = rw ] && case "\$*" in *remount,rw*) exit 1 ;; esac
exit 0
STUB
    for c in sync sleep reboot; do
        printf '#!/bin/sh\necho "%s $*" >> "%s"\n' "$c" "$EVENTS" > "$CARD/bin/$c"
    done
    if [ "$4" = cp ]; then
        printf '#!/bin/sh\nfor a; do d=$a; done\necho part > "$d"\nexit 1\n' > "$CARD/bin/cp"
    fi
    if [ "$4" = term ]; then
        printf '#!/bin/sh\nkill -TERM $PPID\nsleep 1\nexit 0\n' > "$CARD/bin/cp"
        printf '#!/bin/sh\nexit 0\n' > "$CARD/bin/sleep"
    fi
    [ "${5:-}" = nokernel ] && rm -f "$P/flash/KERNEL"
    [ "${5:-}" = nosystem ] && rm -f "$P/flash/SYSTEM"
    chmod +x "$CARD/bin/"*
}

run_install() {
    RC=0
    PATH=$CARD/bin:$PATH ARGON_INSTALL_PREFIX=$P sh "$INSTALL" > "$CARD/out" 2>&1 || RC=$?
}

# fresh install
prepare fresh 1 none none
run_install
[ "$RC" = 0 ] || fail "fresh exit $RC"
cmp -s "$SRC" "$P/flash/post-sysroot.sh" || fail "hook contents differ"
grep -E '^(mount|reboot)' "$EVENTS" | tr '\n' '|' | grep -qx 'mount -o remount,rw .*/flash|mount -o remount,ro .*/flash|reboot |' || fail "event order"
[ ! -s "$CARD/out" ] || fail "stdout not empty: $(cat "$CARD/out")"
absent sleep "$EVENTS"
[ ! -e "$P/flash/post-sysroot.sh.new" ] || fail ".new left"
[ -f "$P/storage/TF2/.logs/argon-xu-install.log" ] || fail "log missing"

# reinstall over argon hook
prepare reinstall 1 argon none
run_install
[ "$RC" = 0 ] || fail "reinstall exit $RC"
cmp -s "$SRC" "$P/flash/post-sysroot.sh" || fail "reinstall did not replace"
contains reboot "$EVENTS"

# foreign hook
prepare foreign 1 foreign none
run_install
[ "$RC" != 0 ] || fail "foreign exit 0"
[ "$(cat "$P/flash/post-sysroot.sh")" = "echo other" ] || fail "foreign hook modified"
absent remount,rw "$EVENTS"; absent reboot "$EVENTS"; contains "sleep 5" "$EVENTS"
contains "not Argon's" "$CARD/out"

# rw failure
prepare rwfail 1 none rw
run_install
[ "$RC" != 0 ] || fail "rw failure exit 0"
absent reboot "$EVENTS"; contains "cannot write TF1" "$CARD/out"; contains "sleep 5" "$EVENTS"

# copy failure
prepare cpfail 1 none cp
run_install
[ "$RC" != 0 ] || fail "cp failure exit 0"
contains remount,ro "$EVENTS"; absent reboot "$EVENTS"
ro_line=$(grep -n 'remount,ro' "$EVENTS" | head -n 1 | cut -d: -f1)
sleep_line=$(grep -n 'sleep 5' "$EVENTS" | head -n 1 | cut -d: -f1)
[ -n "$ro_line" ] && [ -n "$sleep_line" ] && [ "$ro_line" -lt "$sleep_line" ] || fail "ro not restored before sleep"
[ ! -e "$P/flash/post-sysroot.sh.new" ] || fail ".new left after failure"
[ ! -e "$P/flash/post-sysroot.sh" ] || fail "hook written despite failure"
contains "writing TF1 failed" "$CARD/out"

# v2 argon hook is replaced
prepare v2 1 argonv2 none
run_install
[ "$RC" = 0 ] || fail "v2 replace exit $RC"
cmp -s "$SRC" "$P/flash/post-sysroot.sh" || fail "v2 hook not replaced"

# not stock: missing KERNEL, missing SYSTEM
for m in nokernel nosystem; do
    prepare $m 1 none none $m
    run_install
    [ "$RC" != 0 ] || fail "$m exit 0"
    absent remount,rw "$EVENTS"; absent reboot "$EVENTS"
    contains "not running on XU Mini M" "$CARD/out"; contains "sleep 5" "$EVENTS"
done

# SIGTERM while writable restores ro and exits non-zero without rebooting
prepare term 1 none term
run_install
[ "$RC" != 0 ] || fail "signal exit 0"
contains remount,ro "$EVENTS"; absent reboot "$EVENTS"
absent "writing TF1 failed" "$CARD/out"

# an unwritable log directory does not fail the install
prepare nolog 1 none none
mkdir -p "$P/storage/TF2" && : > "$P/storage/TF2/.logs"
run_install
[ "$RC" = 0 ] || fail "unwritable log exit $RC: $(cat "$CARD/out")"
contains reboot "$EVENTS"
[ ! -s "$CARD/out" ] || fail "stdout not empty with bad log"

# missing hook source
prepare nosrc 0 none none
run_install
[ "$RC" != 0 ] || fail "missing source exit 0"
absent remount,rw "$EVENTS"; absent reboot "$EVENTS"
contains "not set up" "$CARD/out"

echo "xu install tests passed"

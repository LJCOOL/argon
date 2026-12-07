#!/bin/sh
# Install Argon: run from stock AmberELEC on the Argon card (TF2).
# Writes the Argon hook onto TF1 (/flash) and reboots into it.
P=${ARGON_INSTALL_PREFIX:-}
LOG=$P/storage/TF2/.logs/argon-xu-install.log
SRC=$P/storage/TF2/boot/xu/post-sysroot.sh
DST=$P/flash/post-sysroot.sh

# A log that cannot be created or written must not break the install.
{ mkdir -p "$P/storage/TF2/.logs" && : >> "$LOG"; } 2>/dev/null || LOG=/dev/null

RW=0
restore_ro() {
    [ "$RW" = 1 ] || return 0
    RW=0
    mount -o remount,ro "$P/flash" >> "$LOG" 2>&1
}

# Restoring is idempotent, so the EXIT trap may run after a signal handler.
trap restore_ro EXIT
trap 'restore_ro; exit 1' HUP INT TERM

die() {
    echo "Install Argon: $*"
    echo "Install Argon: $*" >> "$LOG" 2>/dev/null
    restore_ro
    sleep 5
    exit 1
}

[ -f "$SRC" ] || die "Argon card not set up for XU Mini M"
[ -f "$P/flash/KERNEL" ] && [ -f "$P/flash/SYSTEM" ] || die "not running on XU Mini M stock"

if [ -f "$DST" ]; then
    first=$(head -n 1 "$DST")
    [ "$first" = "# argon-xu-hook v1" ] || case "$first" in
        "# argon-xu-hook"*) ;;
        *) die "TF1 already has a post-sysroot.sh that is not Argon's" ;;
    esac
fi

mount -o remount,rw "$P/flash" >> "$LOG" 2>&1 || die "cannot write TF1"
RW=1

if ! { cp "$SRC" "$DST.new" && sync && mv "$DST.new" "$DST" && sync; } >> "$LOG" 2>&1; then
    rm -f "$DST.new"
    die "writing TF1 failed"
fi

echo "installed hook" >> "$LOG" 2>/dev/null
restore_ro
trap - EXIT
sync
reboot

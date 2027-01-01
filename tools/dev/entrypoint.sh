#!/bin/sh
# Runs as root because new Docker volumes belong to root, then becomes the calling user.
set -eu
: "${ARGON_UID:?}" "${ARGON_GID:?}" "${ARGON_ROOT:?}"
export HOME=/tmp/home
mkdir -p "$HOME" /cache/zig
chown "$ARGON_UID:$ARGON_GID" "$HOME" /cache/zig "$ARGON_ROOT/.zig-cache"
exec setpriv --reuid "$ARGON_UID" --regid "$ARGON_GID" --clear-groups "$@"

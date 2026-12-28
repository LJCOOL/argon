#!/bin/sh
set -eu
[ "$#" -ge 4 ] || { printf 'usage: %s SOURCE_ROOT OUTPUT_IMAGE VERSION PROFILE...\n' "$0" >&2; exit 1; }
SOURCE=$1
OUTPUT=$2
VERSION=$3
shift 3
valid_version() (
    value=$1
    case "$value" in ''|*[!0-9.Bbeta-]*|*..*) exit 1 ;; esac
    base=${value%%-*}
    if [ "$base" != "$value" ]; then
        beta=${value#*-beta.}
        [ "$base-beta.$beta" = "$value" ] || exit 1
        case "$beta" in ''|*[!0-9]*) exit 1 ;; esac
    else
        base=${value%%B*}
        if [ "$base" != "$value" ]; then
            beta=${value#*B}
            case "$beta" in ''|*[!0-9]*) exit 1 ;; esac
        fi
    fi
    old_ifs=$IFS
    IFS=.
    set -- $base
    IFS=$old_ifs
    [ "$#" -eq 3 ] || exit 1
    for part do
        case "$part" in ''|*[!0-9]*) exit 1 ;; esac
    done
    exit 0
)
valid_version "$VERSION" || { printf 'invalid release version\n' >&2; exit 1; }
command -v mksquashfs > /dev/null || { printf 'Install SquashFS tools 4.7.5 and add mksquashfs to PATH\n' >&2; exit 1; }
mksquashfs -version 2>&1 | grep '^mksquashfs version 4\.7\.5 ' > /dev/null || { printf 'SquashFS tools 4.7.5 required\n' >&2; exit 1; }
[ -d "$SOURCE/common" ] || { printf 'runtime source roots missing\n' >&2; exit 1; }
for PROFILE do
    case "$PROFILE" in ''|*[!A-Za-z0-9_-]*) printf 'invalid profile id\n' >&2; exit 1 ;; esac
    [ -d "$SOURCE/profiles/$PROFILE" ] || { printf 'runtime source roots missing\n' >&2; exit 1; }
    unsafe=$(find "$SOURCE/profiles/$PROFILE" ! -type d ! -type f -print)
    [ -z "$unsafe" ] || { printf 'runtime contains symlinks or special files\n' >&2; exit 1; }
done
unsafe=$(find "$SOURCE/common" ! -type d ! -type f -print)
[ -z "$unsafe" ] || { printf 'runtime contains symlinks or special files\n' >&2; exit 1; }
TMP=$(mktemp -d /tmp/argon-runtime-image.XXXXXX)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
mkdir -p "$TMP/tree/profiles"
cp -Rp "$SOURCE/common" "$TMP/tree/common"
LIST=
for PROFILE do
    cp -Rp "$SOURCE/profiles/$PROFILE" "$TMP/tree/profiles/$PROFILE"
    rm -f "$TMP/tree/profiles/$PROFILE/argon-update"
    LIST="$LIST${LIST:+, }\"$PROFILE\""
done
printf 'version = "%s"\nprofiles = [%s]\n' "$VERSION" "$LIST" > "$TMP/tree/release.toml"
mksquashfs "$TMP/tree" "$TMP/runtime.sqfs" -comp gzip -all-root -mkfs-time 0 -all-time 0 -no-xattrs -processors 1 -noappend -no-progress > /dev/null
cp "$TMP/runtime.sqfs" "$OUTPUT.tmp"
chmod 644 "$OUTPUT.tmp"
mv -f "$OUTPUT.tmp" "$OUTPUT"

#!/bin/sh
set -eu
[ "$#" -eq 1 ] || { echo 'usage: version.sh vMAJOR.MINOR.PATCH[-beta.NUMBER]' >&2; exit 1; }
LC_ALL=C ARGON_RELEASE_TAG="$1" awk 'BEGIN {
    tag = ENVIRON["ARGON_RELEASE_TAG"]
    if (tag !~ /^v[0-9]+\.[0-9]+\.[0-9]+(B[0-9]+|-beta\.[0-9]+)?$/) exit 1
    version = substr(tag, 2)
    count = split(version, parts, /[.B]|-beta\./)
    for (i = 1; i <= count; i++) {
        if (parts[i] + 0 > 4294967295) exit 1
    }
    print "version=" version
    print "prerelease=" (version ~ /B|-beta/ ? "true" : "false")
}' || { echo "invalid release tag: $1" >&2; exit 1; }

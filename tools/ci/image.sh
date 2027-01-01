#!/bin/sh
# Provides the image ./dev needs: loads it from a cached archive, or builds it and writes the archive.
set -eu
: "${1:?usage: image.sh ARCHIVE}"
archive=$1
root=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
if [ -f "$archive" ]; then
    docker load --input "$archive"
    "$root/dev" --image
else
    docker save --output "$archive" "$("$root/dev" --image)"
fi

#!/bin/sh
# Publishes a built release on LJCOOL/argon's Releases page.
#
#   zig build package -Dversion=<version>
#   sh tools/publish_release.sh <version>
#
# Tags the vendor/argon commit the release was built from, so the GPL source
# for every shipped core is one click from the release.
set -eu

[ $# -eq 1 ] || { echo "usage: $0 <version>" >&2; exit 2; }
version=$1
tag=v$version
root=$(cd "$(dirname "$0")/.." && pwd)
argon=$root/vendor/argon
repo=LJCOOL/argon

[ -z "$(git -C "$argon" status --porcelain --ignore-submodules=dirty)" ] || { echo "vendor/argon has uncommitted changes" >&2; exit 1; }
git -C "$argon" fetch -q origin
[ -n "$(git -C "$argon" branch -r --contains HEAD)" ] || { echo "vendor/argon HEAD is not pushed" >&2; exit 1; }
commit=$(git -C "$argon" rev-parse HEAD)
grep -qx "Source: https://github.com/$repo/tree/$commit" "$root/dist/common/licenses/SOURCE.txt" ||
    { echo "dist/ was not built from vendor/argon $commit; rebuild it" >&2; exit 1; }
for asset in argon.zip argon-seed.zip argon-release.json; do
    [ -f "$root/dist/$asset" ] || { echo "missing dist/$asset; run zig build package -Dversion=$version" >&2; exit 1; }
done
grep -q "\"$version\"" "$root/dist/argon-release.json" || { echo "dist/argon-release.json is not version $version" >&2; exit 1; }

echo "About to tag $repo $commit as $tag and publish Argon $version."
printf 'Continue? [y/N] '
read -r answer
[ "$answer" = y ] || [ "$answer" = Y ] || { echo "aborted"; exit 1; }

git -C "$argon" tag -a "$tag" -m "Argon $version" "$commit"
git -C "$argon" push origin "$tag"
gh release create "$tag" -R "$repo" --verify-tag --title "Argon $version" \
    "$root/dist/argon.zip" "$root/dist/argon-seed.zip" "$root/dist/argon-release.json"

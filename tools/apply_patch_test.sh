#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
helper=${1:-$root/tools/apply_patch.sh}
fixture=$(mktemp -d "${TMPDIR:-/tmp}/argon-patch-test.XXXXXX")
trap 'rm -rf "$fixture"' EXIT HUP INT TERM
mkdir "$fixture/core"
cat > "$fixture/new.patch" <<'PATCH'
diff --git a/new.txt b/new.txt
new file mode 100644
--- /dev/null
+++ b/new.txt
@@ -0,0 +1 @@
+created
PATCH
sh "$helper" "$fixture/core" "$fixture/new.patch" 2> "$fixture/stderr"
test ! -s "$fixture/stderr"
test "$(cat "$fixture/core/new.txt")" = created
sh "$helper" "$fixture/core" "$fixture/new.patch" 2> "$fixture/stderr"
test ! -s "$fixture/stderr"
printf '%s\n' unrelated > "$fixture/core/new.txt"
if sh "$helper" "$fixture/core" "$fixture/new.patch"; then
    echo 'existing unrelated file must reject the patch' >&2
    exit 1
fi
test "$(cat "$fixture/core/new.txt")" = unrelated

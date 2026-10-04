#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
case_root=$(mktemp -d "${TMPDIR:-/tmp}/argon-profile-updater.XXXXXX")
trap 'rm -rf "$case_root"' EXIT HUP INT TERM
profile=armv7-neon-gnueabihf-glibc217
mkdir -p "$case_root/.updates" "$case_root/.argon/releases/1.2.3/common" "$case_root/.argon/releases/1.2.3/profiles/$profile"
printf '1.2.3\n' > "$case_root/.updates/active-version"
cat > "$case_root/.argon/releases/1.2.3/profiles/$profile/argon" <<'EOF'
#!/bin/sh
printf '%s\n%s\n%s\n' "$ARGON_COMMON_ROOT" "$ARGON_PROFILE_ROOT" "$ARGON_RELEASE_VERSION" > "$ARGON_ENV_CAPTURE"
EOF
chmod 755 "$case_root/.argon/releases/1.2.3/profiles/$profile/argon"
ARGON_ROOT="$case_root" ARGON_ENV_CAPTURE="$case_root/env" ARGON_SUPERVISOR_LOG="$case_root/log" "$script_dir/updater"
printf '%s\n%s\n%s\n' \
    "$case_root/.argon/releases/1.2.3/common" \
    "$case_root/.argon/releases/1.2.3/profiles/$profile" \
    '1.2.3' > "$case_root/expected"
cmp "$case_root/expected" "$case_root/env"

fallback_root=$(mktemp -d "${TMPDIR:-/tmp}/argon-profile-fallback.XXXXXX")
trap 'rm -rf "$case_root" "$fallback_root"' EXIT HUP INT TERM
mkdir -p "$fallback_root/.updates" "$fallback_root/.logs" \
    "$fallback_root/.argon/releases/1.2.3/common" \
    "$fallback_root/.argon/releases/1.2.3/profiles/$profile"
printf '1.2.3\n' > "$fallback_root/.updates/active-version"
cat > "$fallback_root/.argon/releases/1.2.3/profiles/$profile/argon" <<'EOF'
#!/bin/sh
printf 'old\n' > "$ARGON_ENV_CAPTURE"
EOF
chmod 755 "$fallback_root/.argon/releases/1.2.3/profiles/$profile/argon"
cat > "$fallback_root/.argon/releases/1.2.3/profiles/$profile/argon-update" <<'EOF'
#!/bin/sh
count=$(cat "$FAKE_HELPER_COUNT" 2>/dev/null || echo 0)
count=$((count + 1))
printf '%s\n' "$count" > "$FAKE_HELPER_COUNT"
if [ "$count" -eq 1 ]; then
    printf '%s\n' "${ARGON_COMMON_ROOT:-}" > "$FAKE_HELPER_THEME"
    profile=armv7-neon-gnueabihf-glibc217
    mkdir -p "$ARGON_ROOT/.argon/releases/1.2.4/common" "$ARGON_ROOT/.argon/releases/1.2.4/profiles/$profile"
    cat > "$ARGON_ROOT/.argon/releases/1.2.4/profiles/$profile/argon" <<'INNER'
#!/bin/sh
exit 1
INNER
    if [ "${FAKE_PENDING_MODE:-}" = hang ]; then
        cat > "$ARGON_ROOT/.argon/releases/1.2.4/profiles/$profile/argon" <<'INNER'
#!/bin/sh
trap 'exit 143' TERM INT HUP
while :; do sleep 1; done
INNER
    fi
    chmod 755 "$ARGON_ROOT/.argon/releases/1.2.4/profiles/$profile/argon"
    if [ "${FAKE_PENDING_MODE:-}" = missing ]; then
        rm -f "$ARGON_ROOT/.argon/releases/1.2.4/profiles/$profile/argon"
    fi
    printf '1.2.4\n' > "$ARGON_ROOT/.updates/active-version"
    printf '1.2.3\n' > "$ARGON_ROOT/.updates/previous-version"
    printf '1.2.4\n' > "$ARGON_ROOT/.updates/pending-version"
    exit 2
fi
printf '%s\n' "$LD_LIBRARY_PATH" > "$FAKE_HELPER_LIB"
printf '1.2.3\n' > "$ARGON_ROOT/.updates/active-version"
rm -f "$ARGON_ROOT/.updates/pending-version" "$ARGON_ROOT/argon.zip"
exit 0
EOF
chmod 755 "$fallback_root/.argon/releases/1.2.3/profiles/$profile/argon-update"
: > "$fallback_root/argon.zip"
ARGON_ROOT="$fallback_root" ARGON_ENV_CAPTURE="$fallback_root/env" \
    ARGON_SUPERVISOR_LOG="$fallback_root/log" FAKE_HELPER_COUNT="$fallback_root/count" \
    FAKE_HELPER_THEME="$fallback_root/helper-theme" \
    FAKE_HELPER_LIB="$fallback_root/helper-lib" \
    ARGON_BACKOFFS=0 ARGON_SAFE_FAILURES=2 "$script_dir/updater"
[ "$(cat "$fallback_root/count")" = 2 ]
[ "$(cat "$fallback_root/env")" = old ]
[ "$(cat "$fallback_root/helper-theme")" = "$fallback_root/.argon/releases/1.2.3/common" ]
case "$(cat "$fallback_root/helper-lib")" in "$fallback_root/.argon/releases/1.2.3/profiles/$profile/lib:"*) ;; *) exit 1 ;; esac

rm -f "$fallback_root/count" "$fallback_root/env"
: > "$fallback_root/argon.zip"
ARGON_ROOT="$fallback_root" ARGON_ENV_CAPTURE="$fallback_root/env" \
    ARGON_SUPERVISOR_LOG="$fallback_root/log" FAKE_HELPER_COUNT="$fallback_root/count" \
    FAKE_HELPER_THEME="$fallback_root/helper-theme" \
    FAKE_HELPER_LIB="$fallback_root/helper-lib" FAKE_PENDING_MODE=missing \
    ARGON_BACKOFFS=0 ARGON_SAFE_FAILURES=2 "$script_dir/updater"
[ "$(cat "$fallback_root/count")" = 2 ]
[ "$(cat "$fallback_root/env")" = old ]

rm -f "$fallback_root/count" "$fallback_root/env"
: > "$fallback_root/argon.zip"
ARGON_ROOT="$fallback_root" ARGON_ENV_CAPTURE="$fallback_root/env" \
    ARGON_SUPERVISOR_LOG="$fallback_root/log" FAKE_HELPER_COUNT="$fallback_root/count" \
    FAKE_HELPER_THEME="$fallback_root/helper-theme" \
    FAKE_HELPER_LIB="$fallback_root/helper-lib" \
    FAKE_PENDING_MODE=hang ARGON_BOOT_TIMEOUT_SECONDS=1 \
    ARGON_BACKOFFS=0 ARGON_SAFE_FAILURES=2 "$script_dir/updater" > "$fallback_root/output" 2>&1 &
supervisor=$!
(
    sleep 5
    if kill -0 "$supervisor" 2>/dev/null; then
        : > "$fallback_root/timeout"
        kill -TERM "$supervisor" 2>/dev/null || :
    fi
) &
guard=$!
wait "$supervisor" || :
kill "$guard" 2>/dev/null || :
[ ! -e "$fallback_root/timeout" ]
[ "$(cat "$fallback_root/count")" = 2 ]
[ "$(cat "$fallback_root/env")" = old ]
printf 'profile updater tests passed\n'

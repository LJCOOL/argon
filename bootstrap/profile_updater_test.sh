#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
card=$(mktemp -d "${TMPDIR:-/tmp}/argon-profile-updater.XXXXXX")
trap 'rm -rf "$card"' EXIT HUP INT TERM
profile=armv7-neon-gnueabihf-glibc217
mkdir -p "$card/.updates" "$card/.argon/releases/1.2.3/common" "$card/.argon/releases/1.2.3/profiles/$profile"
printf '1.2.3\n' > "$card/.updates/active-version"
cat > "$card/.argon/releases/1.2.3/profiles/$profile/argon" <<'EOF'
#!/bin/sh
printf '%s\n' "$ARGON_RELEASE_VERSION" > "$ARGON_ENV_CAPTURE"
EOF
chmod 755 "$card/.argon/releases/1.2.3/profiles/$profile/argon"
ARGON_ROOT="$card" ARGON_ENV_CAPTURE="$card/seen" ARGON_SUPERVISOR_LOG="$card/log" "$script_dir/updater"
[ "$(cat "$card/seen")" = 1.2.3 ]

cat > "$card/.argon/releases/1.2.3/profiles/$profile/argon-update" <<'EOF'
#!/bin/sh
printf '%s\n' "$ARGON_COMMON_ROOT" > "$ARGON_HELPER_THEME_ROOT"
profile=armv7-neon-gnueabihf-glibc217
mkdir -p "$ARGON_ROOT/.argon/releases/1.2.4/common" "$ARGON_ROOT/.argon/releases/1.2.4/profiles/$profile"
cat > "$ARGON_ROOT/.argon/releases/1.2.4/profiles/$profile/argon" <<'INNER'
#!/bin/sh
printf '%s\n%s\n' "$ARGON_RELEASE_VERSION" "${ARGON_UPDATE_PENDING:-}" > "$ARGON_ENV_CAPTURE"
INNER
chmod 755 "$ARGON_ROOT/.argon/releases/1.2.4/profiles/$profile/argon"
printf '1.2.4\n' > "$ARGON_ROOT/.updates/active-version"
rm -f "$ARGON_ROOT/argon.zip"
EOF
chmod 755 "$card/.argon/releases/1.2.3/profiles/$profile/argon-update"
: > "$card/argon.zip"
ARGON_ROOT="$card" ARGON_ENV_CAPTURE="$card/seen" ARGON_HELPER_THEME_ROOT="$card/theme-root" \
    ARGON_SUPERVISOR_LOG="$card/log" "$script_dir/updater"
[ "$(cat "$card/theme-root")" = "$card/.argon/releases/1.2.3/common" ]
printf '1.2.4\n\n' > "$card/expected"
cmp "$card/expected" "$card/seen"
[ ! -e "$card/.updates/pending-version" ]
[ ! -e "$card/.updates/boot-ok" ]
printf 'profile updater tests passed\n'

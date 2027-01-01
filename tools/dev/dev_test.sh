#!/bin/sh
# Tests ./dev against a stub docker that logs its arguments, one per line.
set -eu
unset ARGON_DEV ARGON_DEV_IMAGE
here=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
source_root=$(CDPATH= cd -- "$here/../.." && pwd)
fixture=$(mktemp -d)
fixture=$(CDPATH= cd -- "$fixture" && pwd -P)
trap 'rm -rf "$fixture"' EXIT HUP INT TERM

fail() {
    echo "dev: $*" >&2
    exit 1
}

repo="$fixture/a repo"
worktree="$fixture/linked tree"
mkdir -p "$repo/tools/dev" "$repo/sub" "$repo/vendor/libretro-common" "$fixture/bin"
[ -f "$source_root/dev" ] || fail 'the dev script does not exist'
cp "$source_root/dev" "$repo/dev"
cp "$here/Dockerfile" "$here/entrypoint.sh" "$here/verify-tools.sh" "$repo/tools/dev/"
touch "$repo/sub/keep" "$repo/vendor/libretro-common/keep"
git -C "$repo" init -q
git -C "$repo" add .
git -C "$repo" -c user.name=test -c user.email=test@invalid -c commit.gpgsign=false commit -qm fixture
git -C "$repo" worktree add -q -b linked "$worktree"
ln -s "$repo" "$fixture/link"

export LOG="$fixture/log" REMOVED="$fixture/removed" BUILT="$fixture/built"
cat > "$fixture/bin/docker" <<'STUB'
#!/bin/sh
[ -z "${DOCKER_DOWN:-}" ] || { echo "$DOCKER_DOWN" >&2; exit 1; }
case "$1 ${2:-}" in
    'info '*) exit ;;
    'image inspect') [ -z "${IMAGE_MISSING:-}" ]; exit ;;
    'build '*) echo 'build output'; touch "$BUILT"; exit "${DOCKER_BUILD_STATUS:-0}" ;;
    'volume create') printf '%s\n' "$@" >> "$LOG.volumes"; echo created; exit ;;
    'volume ls')
        case "$*" in *label=argon.dev=cache*) printf 'argon-zig-global\nargon-zig-local-aaa\n' ;; *) echo unrelated ;; esac
        exit ;;
    'volume inspect') echo '/some/root'; exit ;;
    'volume rm')
        for last; do :; done
        [ "$last" != "${VOLUME_IN_USE:-}" ] || { echo 'volume is in use' >&2; exit 1; }
        echo "$last" >> "$REMOVED"; exit ;;
    'run '*) printf '%s\n' "$@" > "$LOG"; exit "${DOCKER_RUN_STATUS:-0}" ;;
esac
echo "unexpected docker call: $*" >&2
exit 98
STUB
chmod +x "$fixture/bin/docker"
PATH="$fixture/bin:$PATH"
export PATH

script="$repo/dev"
run_from() {
    from=$1
    shift
    rm -f "$LOG" "$LOG.volumes"
    status=0
    (cd "$from" && sh "$script" "$@") > "$fixture/out" 2> "$fixture/err" < /dev/null || status=$?
}
expect_arg() { grep -qxF -- "$1" "$LOG" || { cat "$LOG" >&2; fail "docker was not given: $1"; }; }
expect_no_arg() { ! grep -qxF -- "$1" "$LOG" || fail "docker was given: $1"; }
expect_workdir() { expect_arg "--workdir=$1"; }
expect_status() { [ "$status" -eq "$1" ] || { cat "$fixture/err" >&2; fail "exit status $status, expected $1"; }; }
expect_stderr() { grep -qxF -- "$1" "$fixture/err" || { cat "$fixture/err" >&2; fail "missing message: $1"; }; }
local_volume() { sed -n 's/.*source=\(argon-zig-local-[^,]*\),.*/\1/p' "$LOG"; }

# Mounts, from the main checkout.
run_from "$repo" true
expect_status 0
expect_arg "type=bind,source=$repo,target=$repo"
expect_arg "type=bind,source=$repo/.git,target=$repo/.git,readonly"
expect_arg "ARGON_UID=$(id -u)"
expect_arg "ARGON_GID=$(id -g)"
expect_arg "ARGON_ROOT=$repo"
expect_arg --rm
expect_arg --init
expect_no_arg -t
[ ! -s "$fixture/err" ] || { cat "$fixture/err" >&2; fail 'a normal run printed to stderr'; }
[ -d "$repo/.zig-cache" ] || fail '.zig-cache was not created before mounting over it'
main_volume=$(local_volume)
[ -n "$main_volume" ] || fail 'no local cache volume'
expect_arg "type=volume,source=$main_volume,target=$repo/.zig-cache"
expect_arg 'type=volume,source=argon-zig-global,target=/cache/zig'
grep -qxF "argon.dev.root=$repo" "$LOG.volumes" || fail 'the local volume does not record its checkout'

# A linked worktree also gets the main repository's git data, and its own cache.
mkdir -p "$worktree/vendor/libretro-common"
script="$worktree/dev"
run_from "$worktree" true
expect_arg "type=bind,source=$worktree,target=$worktree"
expect_arg "type=bind,source=$repo/.git,target=$repo/.git,readonly"
[ "$(local_volume)" != "$main_volume" ] || fail 'two checkouts share a local cache volume'
script="$repo/dev"

# The working directory follows the caller.
run_from "$repo/sub" true
expect_workdir "$repo/sub"
run_from "$fixture/link/sub" true
expect_workdir "$repo/sub"
script="$fixture/link/dev"
run_from "$fixture/link/sub" true
expect_workdir "$repo/sub"
script="$repo/dev"
run_from / true
expect_workdir "$repo"
# A sibling whose name merely starts with the checkout's is outside it.
mkdir -p "$fixture/a repo two"
run_from "$fixture/a repo two" true
expect_workdir "$repo"

# Arguments and exit codes pass through unchanged.
run_from "$repo" echo 'two words' '$HOME' ''
expect_arg 'two words'
expect_arg '$HOME'
[ "$(tail -n 1 "$LOG")" = '' ] || fail 'an empty argument was dropped'
export DOCKER_RUN_STATUS=17
run_from "$repo" true
expect_status 17
unset DOCKER_RUN_STATUS
run_from "$repo"
[ "$(tail -n 1 "$LOG")" = bash ] || fail 'no command did not open bash'

# Docker problems are reported in one line.
export DOCKER_DOWN='Cannot connect to the Docker daemon at unix:///var/run/docker.sock.'
run_from "$repo" true
expect_status 1
expect_stderr 'dev: Docker is not running; start it and try again'
DOCKER_DOWN='permission denied while trying to connect to the docker API at unix:///var/run/docker.sock'
run_from "$repo" true
expect_status 1
expect_stderr 'dev: Docker refused this user; see Building in README.md, and do not use sudo'
unset DOCKER_DOWN

# sudo would leave files owned by root in the checkout and the caches.
mkdir "$fixture/root-bin"
printf '#!/bin/sh\necho 0\n' > "$fixture/root-bin/id"
chmod +x "$fixture/root-bin/id"
normal_path=$PATH
PATH="$fixture/root-bin:$PATH" SUDO_UID=501
export SUDO_UID
run_from "$repo" true
expect_status 1
expect_stderr 'dev: run ./dev without sudo'
[ ! -f "$LOG" ] || fail 'ran a command under sudo'
unset SUDO_UID
run_from "$repo" true
expect_status 0
PATH=$normal_path
mkdir "$fixture/no-docker"
for tool in sh git dirname id; do ln -s "$(command -v "$tool")" "$fixture/no-docker/$tool"; done
status=0
(cd "$repo" && PATH="$fixture/no-docker" sh ./dev true) 2> "$fixture/err" || status=$?
expect_status 127
expect_stderr 'dev: Docker is not installed; see Building in README.md'

# Missing submodules warn without stopping.
rm "$repo/vendor/libretro-common/keep"
run_from "$repo" true
expect_status 0
expect_stderr 'dev: submodules are not checked out; run: make init'
touch "$repo/vendor/libretro-common/keep"

# Distribution packages of Docker may lack BuildKit.
! grep -nE -- '--chmod|--mount=|^# *syntax=' "$here/Dockerfile" || fail 'the Dockerfile needs BuildKit'

# --image builds only when needed, prints only the tag, and the tag follows the image files.
run_from "$repo" --image
[ ! -f "$BUILT" ] || fail 'rebuilt an image that exists'
first_tag=$(cat "$fixture/out")
case "$first_tag" in argon-dev:????????????) ;; *) fail "unexpected image tag: $first_tag" ;; esac
run_from "$repo" true
expect_arg "$first_tag"
expect_arg "ARGON_DEV_IMAGE=$first_tag"
echo '# edited' >> "$repo/tools/dev/Dockerfile"
export IMAGE_MISSING=1
run_from "$repo" --image
[ -f "$BUILT" ] || fail 'did not build a missing image'
second_tag=$(cat "$fixture/out")
case "$second_tag" in argon-dev:????????????) ;; *) fail "stdout was not only the tag: $second_tag" ;; esac
[ "$first_tag" != "$second_tag" ] || fail 'editing the Dockerfile did not change the image tag'
export DOCKER_BUILD_STATUS=5
run_from "$repo" true
[ "$status" -ne 0 ] && [ ! -f "$LOG" ] || fail 'ran a command after the image failed to build'
unset IMAGE_MISSING DOCKER_BUILD_STATUS

# clean removes only this project's volumes and reports the ones it cannot.
run_from "$repo" clean
expect_status 0
[ "$(cat "$REMOVED")" = "$(printf 'argon-zig-global\nargon-zig-local-aaa')" ] || fail 'clean removed the wrong volumes'
grep -q '/some/root' "$fixture/out" || fail 'clean did not say which checkout a volume belongs to'
rm "$REMOVED"
export VOLUME_IN_USE=argon-zig-global
run_from "$repo" clean
expect_status 1
[ "$(cat "$REMOVED")" = argon-zig-local-aaa ] || fail 'clean stopped at a volume in use'

# Inside the container ./dev just runs the command.
rm -f "$LOG"
output=$(cd "$repo" && ARGON_DEV=1 sh ./dev echo hi)
[ "$output" = hi ] && [ ! -f "$LOG" ] || fail 'did not run directly inside the container'

printf 'dev: ok\n'

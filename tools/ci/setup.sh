#!/bin/sh
set -eu
[ "$(uname -s)" = Linux ] || { echo 'CI setup requires Linux' >&2; exit 1; }
: "${RUNNER_TEMP:?RUNNER_TEMP must name runner scratch storage}"
: "${GITHUB_PATH:?GITHUB_PATH must name the runner path file}"
case "$(uname -m)" in
    x86_64)
        zig_arch=x86_64
        zig_sha=70e49664a74374b48b51e6f3fdfbf437f6395d42509050588bd49abe52ba3d00 ;;
    aarch64|arm64)
        zig_arch=aarch64
        zig_sha=ea4b09bfb22ec6f6c6ceac57ab63efb6b46e17ab08d21f69f3a48b38e1534f17 ;;
    *) echo 'unsupported CI runner architecture' >&2; exit 1 ;;
esac
if [ "$(id -u)" -eq 0 ]; then
    apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        build-essential ca-certificates curl git patch python3 unzip xz-utils \
        zlib1g-dev liblzma-dev liblzo2-dev liblz4-dev libzstd-dev
else
    sudo apt-get update
    sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        build-essential ca-certificates curl git patch python3 unzip xz-utils \
        zlib1g-dev liblzma-dev liblzo2-dev liblz4-dev libzstd-dev
fi
ci_tools="$RUNNER_TEMP/argon-ci-tools"
mkdir -p "$ci_tools/bin"
curl --fail --location --retry 3 "https://ziglang.org/download/0.16.0/zig-$zig_arch-linux-0.16.0.tar.xz" -o "$ci_tools/zig.tar.xz"
printf '%s  %s\n' "$zig_sha" "$ci_tools/zig.tar.xz" | sha256sum --check --strict
mkdir -p "$ci_tools/zig"
tar -xJf "$ci_tools/zig.tar.xz" -C "$ci_tools/zig" --strip-components=1
ln -sf "$ci_tools/zig/zig" "$ci_tools/bin/zig"
curl --fail --location --retry 3 \
    https://github.com/plougher/squashfs-tools/releases/download/4.7.5/squashfs-tools-4.7.5.tar.gz \
    -o "$ci_tools/squashfs.tar.gz"
printf '%s  %s\n' 547b7b7f4d2e44bf91b6fc554664850c69563701deab9fd9cd7e21f694c88ea6 "$ci_tools/squashfs.tar.gz" | sha256sum --check --strict
mkdir -p "$ci_tools/squashfs"
tar -xzf "$ci_tools/squashfs.tar.gz" -C "$ci_tools/squashfs" --strip-components=1
make -C "$ci_tools/squashfs/squashfs-tools" -j2
install -m 0755 "$ci_tools/squashfs/squashfs-tools/mksquashfs" "$ci_tools/squashfs/squashfs-tools/unsquashfs" "$ci_tools/bin/"
[ "$("$ci_tools/bin/zig" version)" = 0.16.0 ]
for tool in mksquashfs unsquashfs; do
    "$ci_tools/bin/$tool" -version > "$ci_tools/$tool-version.txt" 2>&1
    head -n 1 "$ci_tools/$tool-version.txt"
    case "$(head -n 1 "$ci_tools/$tool-version.txt")" in
        "$tool version 4.7.5 "*) ;;
        *) echo "unexpected $tool version" >&2; exit 1 ;;
    esac
done
printf '%s\n' "$ci_tools/bin" >> "$GITHUB_PATH"

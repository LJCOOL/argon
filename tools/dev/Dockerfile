# The Linux environment Argon is built, tested and packaged in, locally and in CI.
# It holds tools only; ./dev mounts the source. Editing this file makes ./dev rebuild it.
FROM ubuntu:22.04@sha256:f8094bc50f643efc04935a4bc01e4050c7e117cfaefc6653c8215aa876f7762f

RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        build-essential ca-certificates curl ffmpeg git patch python3 python3-pil unzip xz-utils \
        zlib1g-dev liblzma-dev liblzo2-dev liblz4-dev libzstd-dev \
    && rm -rf /var/lib/apt/lists/*

RUN set -eu; \
    case "$(uname -m)" in \
        x86_64) arch=x86_64 sha=70e49664a74374b48b51e6f3fdfbf437f6395d42509050588bd49abe52ba3d00 ;; \
        aarch64) arch=aarch64 sha=ea4b09bfb22ec6f6c6ceac57ab63efb6b46e17ab08d21f69f3a48b38e1534f17 ;; \
        *) echo "unsupported architecture: $(uname -m)" >&2; exit 1 ;; \
    esac; \
    curl --fail --location --retry 3 "https://ziglang.org/download/0.16.0/zig-$arch-linux-0.16.0.tar.xz" -o /tmp/zig.tar.xz; \
    echo "$sha  /tmp/zig.tar.xz" | sha256sum --check --strict; \
    mkdir /opt/zig; \
    tar -xJf /tmp/zig.tar.xz -C /opt/zig --strip-components=1 --no-same-owner; \
    ln -s /opt/zig/zig /usr/local/bin/zig; \
    rm /tmp/zig.tar.xz

# Ubuntu's own SquashFS tools are too old for the early-boot images.
RUN set -eu; \
    curl --fail --location --retry 3 \
        https://github.com/plougher/squashfs-tools/releases/download/4.7.5/squashfs-tools-4.7.5.tar.gz \
        -o /tmp/squashfs.tar.gz; \
    echo "547b7b7f4d2e44bf91b6fc554664850c69563701deab9fd9cd7e21f694c88ea6  /tmp/squashfs.tar.gz" | sha256sum --check --strict; \
    mkdir /tmp/squashfs; \
    tar -xzf /tmp/squashfs.tar.gz -C /tmp/squashfs --strip-components=1; \
    make -C /tmp/squashfs/squashfs-tools -j2; \
    install -m 0755 /tmp/squashfs/squashfs-tools/mksquashfs /tmp/squashfs/squashfs-tools/unsquashfs /usr/local/bin/; \
    rm -rf /tmp/squashfs /tmp/squashfs.tar.gz

COPY verify-tools.sh /tmp/verify-tools.sh
RUN sh /tmp/verify-tools.sh /usr/local/bin && rm /tmp/verify-tools.sh

# The checkout can look foreign to git, and its git data is mounted read-only.
RUN git config --system safe.directory '*'
ENV GIT_OPTIONAL_LOCKS=0 ARGON_DEV=1 ZIG_GLOBAL_CACHE_DIR=/cache/zig

COPY --chmod=755 entrypoint.sh /usr/local/bin/argon-entrypoint
ENTRYPOINT ["/usr/local/bin/argon-entrypoint"]
CMD ["bash"]

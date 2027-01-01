# Shared by every makefile: the host check and the device profiles.

# Git runs on the developer's machine, so `make init` is the one goal macOS may run.
HOST_OS ?= $(shell uname -s)
ifeq ($(HOST_OS),Darwin)
ifneq ($(filter-out init,$(or $(MAKECMDGOALS),all)),)
$(error Argon builds on Linux. Run this through ./dev, for example: ./dev zig build test)
endif
endif

# Device profiles. Values mirror build/devices.zig.

PROFILES_ALL := armv7-neon-gnueabihf-glibc217 aarch64-gnu-glibc217 aarch64-a35-gnu-glibc217

CORE_TARGET_armv7-neon-gnueabihf-glibc217 := arm-linux-gnueabihf.2.17.0
SIMD_CFLAGS_armv7-neon-gnueabihf-glibc217 := -mfpu=neon-vfpv4 -mfloat-abi=hard -marm
CPU_CFLAG_armv7-neon-gnueabihf-glibc217 := -mcpu=cortex_a7

CORE_TARGET_aarch64-gnu-glibc217 := aarch64-linux-gnu.2.17.0
SIMD_CFLAGS_aarch64-gnu-glibc217 :=
CPU_CFLAG_aarch64-gnu-glibc217 := -mcpu=cortex_a53

CORE_TARGET_aarch64-a35-gnu-glibc217 := aarch64-linux-gnu.2.17.0
SIMD_CFLAGS_aarch64-a35-gnu-glibc217 :=
CPU_CFLAG_aarch64-a35-gnu-glibc217 := -mcpu=cortex_a35

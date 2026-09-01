#!/bin/sh




set -e

ZIG_TARGET="arm-linux-gnueabihf.2.17"
CORE_DIR="vendor/cores/fake-08"
LIB_DIR="$CORE_DIR/libs"
SRC_DIR="$CORE_DIR/source"
PLAT_DIR="$CORE_DIR/platform/libretro"
OUT_DIR="${1:-$PLAT_DIR}"
OUTPUT="fake08_miyoomini_libretro.so"

ZIG="zig cc -target $ZIG_TARGET"
ZIG_CXX="$ZIG -x c++"

CFLAGS="-O2 -fPIC -Wall -D__LIBRETRO__ -DMINIZ_NO_TIME -ffunction-sections -fno-rtti"
CFLAGS="$CFLAGS -mfpu=neon-vfpv4 -mfloat-abi=hard -marm -mcpu=cortex_a7"
CFLAGS="$CFLAGS -D_NEED_FULL_PATH_"
CXXFLAGS="$CFLAGS -std=gnu++17"

INCFLAGS="-I$LIB_DIR/z8lua -I$LIB_DIR/simpleini -I$LIB_DIR/miniz -I$LIB_DIR/lodepng -I$SRC_DIR -I$PLAT_DIR -I$LIB_DIR/z8lua/libretro-common/include"

echo "Building FAKE-08 for ARM Linux..."
rm -f "$OUT_DIR"/*.o "$OUT_DIR/$OUTPUT"


C_SOURCES=$(find "$LIB_DIR" "$SRC_DIR" "$PLAT_DIR" -name "*.c" 2>/dev/null)
for src in $C_SOURCES; do
  obj="${src%.c}.o"
  echo "  C++ (forced): $(basename $src)"
  $ZIG_CXX $CXXFLAGS $INCFLAGS -c "$src" -o "$obj" 2>/dev/null || \
  $ZIG_CXX $CXXFLAGS $INCFLAGS -Wno-nullability-completeness -c "$src" -o "$obj"
done


CXX_SOURCES=$(find "$SRC_DIR" "$PLAT_DIR" -name "*.cpp" 2>/dev/null)
for src in $CXX_SOURCES; do
  obj="${src%.cpp}.o"
  echo "  C++: $(basename $src)"
  $ZIG_CXX $CXXFLAGS $INCFLAGS -c "$src" -o "$obj"
done


OBJECTS=$(find "$LIB_DIR" "$SRC_DIR" "$PLAT_DIR" -name "*.o" 2>/dev/null)


echo "  Linking: $OUTPUT"
$ZIG -shared -o "$OUT_DIR/$OUTPUT" $OBJECTS -lm

echo "  Done: $OUT_DIR/$OUTPUT"
file "$OUT_DIR/$OUTPUT"

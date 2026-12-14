#!/bin/sh
# Checks that a save made with a standard pad makes the game detect a plugged DualShock.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
core=$root/cores/pcsx_rearmed
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/test.c" <<'C'
#include "pad.c"

static int replugs(int saved, int plugged)
{
	padReset();
	g.pads[0].controllerType = saved;
	padStateLoaded(0, plugged);
	return g.replug_frame != 0;
}

int main(void)
{
	if (!replugs(PSE_PAD_TYPE_STANDARD, PSE_PAD_TYPE_ANALOGPAD))
		return puts("FAIL: old save does not replug the DualShock"), 1;
	if (replugs(PSE_PAD_TYPE_ANALOGPAD, PSE_PAD_TYPE_ANALOGPAD))
		return puts("FAIL: DualShock save replugs"), 1;
	if (replugs(PSE_PAD_TYPE_STANDARD, PSE_PAD_TYPE_STANDARD))
		return puts("FAIL: standard pad replugs"), 1;
	if (replugs(0, PSE_PAD_TYPE_ANALOGPAD))
		return puts("FAIL: save from before the first pad poll replugs"), 1;
	return 0;
}
C
cat > "$tmp/stubs.c" <<'C'
#include "psxcommon.h"
#include "plugins.h"
PcsxConfig Config;
struct PcsxSaveFuncs SaveFuncs;
u32 frame_counter;
void SysPrintf(const char *fmt, ...) { (void)fmt; }
void PAD1_readPort(PadDataS *pad, int *multitap) { (void)pad; (void)multitap; }
void PAD2_readPort(PadDataS *pad, int *multitap) { (void)pad; (void)multitap; }
GPUgetScreenInfo GPU_getScreenInfo;
void pl_gun_byte2(int port, unsigned char byte) { (void)port; (void)byte; }
void plat_trigger_vibrate(int pad, int low, int high) { (void)pad; (void)low; (void)high; }
C
cc -w -I "$core/libpcsxcore" -I "$core/include" -o "$tmp/test" "$tmp/test.c" "$tmp/stubs.c"
"$tmp/test"
echo "pad state: ok"

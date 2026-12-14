#!/bin/sh
# Checks when a DualShock's left stick counts as a d-pad press.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/test.c" <<'C'
#include <stdio.h>
#include "argon_stick_dpad.h"

int main(void)
{
	static const struct { int x, y; unsigned held, want; } cases[] = {
		{ 0, 0, 0, 0 },
		{ 0, -32768, 0, 1 },
		{ 0, 32767, 0, 2 },
		{ -32768, 0, 0, 4 },
		{ 32767, 0, 0, 8 },
		{ 17000, 17000, 0, 10 },
		/* Between the thresholds a direction only stays held. */
		{ 12000, 0, 0, 0 },
		{ 12000, 0, 8, 8 },
		{ 12000, 0, 4, 0 },
		{ 11000, 0, 8, 0 },
	};
	unsigned i, bad = 0;

	for (i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
		unsigned got = argon_stick_dpad(cases[i].x, cases[i].y, cases[i].held);
		if (got != cases[i].want) {
			printf("FAIL: case %u: got %u, want %u\n", i, got, cases[i].want);
			bad = 1;
		}
	}
	return bad;
}
C
cc -Wall -Werror -I "$root/cores/pcsx_rearmed/frontend" -o "$tmp/test" "$tmp/test.c"
"$tmp/test"
echo "stick dpad: ok"

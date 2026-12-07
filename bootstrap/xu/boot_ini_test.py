#!/usr/bin/env python3
"""Checks the XU Mini M boot.ini files always fall through to the stock boot."""
import pathlib
import unittest

HERE = pathlib.Path(__file__).resolve().parent
STOCK_LINE = "sysboot mmc 1:1 any ${scriptaddr} /extlinux/rk3562-magicx-linux.dtb.conf"
STOCK_SETENVS = [
    'setenv fdt_addr_r "0x01f00000"',
    'setenv kernel_addr_r "0x02008000"',
    'setenv scriptaddr "0x00500000"',
    'setenv loadaddr "0x00200000"',
    'setenv dtb_name "rk3562-magicx-linux.dtb"',
]


def lines(name):
    return (HERE / name).read_text().splitlines()


class BootIniTest(unittest.TestCase):
    def check_common(self, name, card_test="if test -e mmc 0:1 ", expected_boots=1):
        text = lines(name)
        stripped = [line.strip() for line in text]
        self.assertEqual(text[0], "odroidgoa-uboot-config")
        self.assertEqual([line for line in text if line.strip()][-1], STOCK_LINE)
        for setenv in STOCK_SETENVS:
            self.assertIn(setenv, stripped)
        for line in stripped:
            for word in ("reset", "poweroff", "bootm"):
                self.assertNotIn(word, line)
        conditions = []  # the enclosing if lines, outermost first
        inside_card_test = False
        boots = 0
        for line in stripped:
            if line.startswith("if "):
                if not conditions:
                    inside_card_test = line.startswith(card_test) and "mmc 1:" not in line
                conditions.append(line)
            elif line == "fi":
                conditions.pop()
            command = line.split(" ", 1)[0]
            if "fatload" in line or command == "booti":
                self.assertTrue(conditions and inside_card_test, line)
            if command == "booti":
                boots += 1
                # A failed KERNEL or dtb load must skip booti and fall through to stock.
                self.assertIn("fatload mmc 1:1 ${kernel_addr_r} KERNEL", conditions[-1])
                self.assertIn("fatload mmc 1:1 ${fdt_addr_r} ${dtb_name}", conditions[-1])
        self.assertEqual(conditions, [])
        self.assertEqual(boots, expected_boots)
        self.assertIn('setenv argon_initrd_addr "0x0a000000"', stripped)
        bootargs = [line for line in stripped if line.startswith("setenv bootargs ")]
        self.assertEqual(len(bootargs), expected_boots)
        for args in bootargs:
            self.assertTrue(args.rstrip('"').endswith(" panic=0"), args)
            self.assertIn("fbcon=rotate:1", args)
        return stripped

    def test_boot_ini(self):
        self.check_common("boot.ini")

    def test_probe_boot_ini(self):
        # TF2's U-Boot slot is unverified, so the probe tries 0 then 2, using
        # fatload rather than test -e as the card check, and never writes to TF1.
        stripped = self.check_common("probe-boot.ini", card_test="if fatload mmc ", expected_boots=2)
        for slot in ("0", "2"):
            self.assertIn(f"fatwrite mmc {slot}:1 ${{loadaddr}} argon-probe/uboot-env-mmc{slot}.txt ${{filesize}}", stripped)
        self.assertFalse([line for line in stripped if line.startswith("fatwrite mmc 1:")])


if __name__ == "__main__":
    unittest.main()

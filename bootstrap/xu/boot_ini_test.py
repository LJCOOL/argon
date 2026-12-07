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
    def check_common(self, name):
        text = lines(name)
        stripped = [line.strip() for line in text]
        self.assertEqual(text[0], "odroidgoa-uboot-config")
        self.assertEqual([line for line in text if line.strip()][-1], STOCK_LINE)
        for setenv in STOCK_SETENVS:
            self.assertIn(setenv, stripped)
        for line in stripped:
            for word in ("reset", "poweroff", "bootm"):
                self.assertNotIn(word, line)
        depth = 0
        inside_card_test = False
        for line in stripped:
            if line.startswith("if "):
                if depth == 0:
                    inside_card_test = line.startswith("if test -e mmc 0:1 ")
                depth += 1
            elif line == "fi":
                depth -= 1
            command = line.split(" ", 1)[0]
            if "fatload" in line or command == "booti":
                self.assertTrue(depth > 0 and inside_card_test, line)
        self.assertEqual(depth, 0)
        bootargs = [line for line in stripped if line.startswith("setenv bootargs ")]
        self.assertEqual(len(bootargs), 1)
        self.assertIn("panic=20", bootargs[0])
        self.assertIn("fbcon=rotate:1", bootargs[0])
        return stripped

    def test_boot_ini(self):
        self.check_common("boot.ini")

    def test_probe_boot_ini(self):
        stripped = self.check_common("probe-boot.ini")
        first_fatwrite = next(i for i, line in enumerate(stripped) if line.startswith("fatwrite "))
        first_fatload = next(i for i, line in enumerate(stripped) if "fatload " in line)
        self.assertLess(first_fatwrite, first_fatload)


if __name__ == "__main__":
    unittest.main()

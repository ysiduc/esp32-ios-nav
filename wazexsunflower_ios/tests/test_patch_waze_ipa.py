import pathlib
import plistlib
import struct
import sys
import unittest
import zipfile

SCRIPTS_DIR = pathlib.Path(__file__).resolve().parents[1] / "scripts"
sys.path.insert(0, str(SCRIPTS_DIR))

import patch_waze_ipa as pwi


def build_synthetic_macho(dylib_name: str = "@rpath/Existing.framework/Existing") -> bytes:
    name_bytes = dylib_name.encode("utf-8") + b"\x00"
    lc_size = (24 + len(name_bytes) + 7) & ~7
    lc_existing = (struct.pack("<6I", pwi.LC_LOAD_DYLIB, lc_size, 24, 0, 0, 0) + name_bytes).ljust(
        lc_size, b"\x00"
    )
    seg_size = 72 + 80
    # section file offset at 512 bytes leaves plenty of zero padding
    sect = bytearray(80)
    struct.pack_into("<I", sect, 48, 512)
    seg = bytearray(72)
    struct.pack_into("<2I", seg, 0, pwi.LC_SEGMENT_64, seg_size)
    struct.pack_into("<I", seg, 64, 1)
    cmds = bytes(seg) + bytes(sect) + lc_existing
    header = struct.pack("<8I", pwi.MH_MAGIC_64, 0x0100000C, 0, 2, 2, len(cmds), 0, 0)
    buf = bytearray(1024)
    buf[:32] = header
    buf[32 : 32 + len(cmds)] = cmds
    return bytes(buf)


class PatchWazeIpaTests(unittest.TestCase):
    def test_inject_load_dylib_appends_and_is_idempotent(self):
        orig = build_synthetic_macho()
        patched = pwi.inject_load_dylib(orig, pwi.DYLIB_PATH)
        self.assertEqual(len(patched), len(orig))
        magic, _, _, _, ncmds, sizeofcmds, _, _ = struct.unpack("<8I", patched[:32])
        self.assertEqual(magic, pwi.MH_MAGIC_64)
        self.assertEqual(ncmds, 3)
        self.assertGreater(sizeofcmds, struct.unpack("<I", orig[20:24])[0])
        self.assertEqual(sizeofcmds % 8, 0)
        dylibs = pwi.list_loaded_dylibs(patched)
        self.assertIn("@rpath/Existing.framework/Existing", dylibs)
        self.assertIn(pwi.DYLIB_PATH, dylibs)
        # Idempotent second pass
        patched2 = pwi.inject_load_dylib(patched, pwi.DYLIB_PATH)
        self.assertEqual(patched2, patched)

    def test_inject_load_dylib_on_real_333_ipa_header(self):
        ipa_path = pathlib.Path("/home/ysiduc/Downloads/11/333.ipa")
        if not ipa_path.is_file():
            self.skipTest("333.ipa not present")
        with zipfile.ZipFile(ipa_path, "r") as z:
            raw = z.read(pwi.EXECUTABLE_ENTRY)
        # Test in-memory header + first 32KB (section offset is 16384)
        patched = pwi.inject_load_dylib(raw, pwi.DYLIB_PATH)
        dylibs = pwi.list_loaded_dylibs(patched)
        self.assertIn("@rpath/WazeMod.framework/WazeMod", dylibs)
        self.assertIn(pwi.DYLIB_PATH, dylibs)

    def test_patch_info_plist_preserves_bundle_id_and_adds_permissions(self):
        orig = plistlib.dumps(
            {
                "CFBundleIdentifier": "com.waze.iphone",
                "CFBundleDisplayName": "Waze",
                "UIBackgroundModes": ["audio", "location"],
            },
            fmt=plistlib.FMT_BINARY,
        )
        patched = plistlib.loads(pwi.patch_info_plist(orig))
        self.assertEqual(patched["CFBundleIdentifier"], "com.waze.iphone")
        self.assertEqual(patched["CFBundleDisplayName"], "WazexSunflower")
        self.assertIn("bluetooth-central", patched["UIBackgroundModes"])
        self.assertTrue(patched["NSAppTransportSecurity"]["NSAllowsArbitraryLoads"])
        self.assertNotIn("CFBundleIconName", patched["CFBundleIcons"]["CFBundlePrimaryIcon"])


if __name__ == "__main__":
    unittest.main()

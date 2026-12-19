#!/usr/bin/env python3
"""Injects SunflowerESP32.framework into WazeMod iOS IPA (333.ipa),
updates display name to WazexSunflower, replaces AppIcon with Sunflower icon,
adds required permissions/background modes, and preserves Bundle ID com.waze.iphone."""
from __future__ import annotations

import argparse
import io
import os
import pathlib
import plistlib
import stat
import struct
import zipfile
from typing import Dict, Set

from PIL import Image

MH_MAGIC_64 = 0xFEEDFACF
LC_SEGMENT_64 = 0x19
LC_LOAD_DYLIB = 0x0C
LC_LOAD_WEAK_DYLIB = 0x80000018
LC_REEXPORT_DYLIB = 0x8000001C

DYLIB_PATH = "@rpath/SunflowerESP32.framework/SunflowerESP32"
APP_BUNDLE_DIR = "Payload/Waze.app"
EXECUTABLE_ENTRY = f"{APP_BUNDLE_DIR}/Waze"
INFO_PLIST_ENTRY = f"{APP_BUNDLE_DIR}/Info.plist"


def list_loaded_dylibs(macho_bytes: bytes) -> list[str]:
    if len(macho_bytes) < 32:
        raise ValueError("Mach-O buffer too small")
    magic, _, _, _, ncmds, sizeofcmds, _, _ = struct.unpack("<8I", macho_bytes[:32])
    if magic != MH_MAGIC_64:
        raise ValueError(f"Unsupported Mach-O magic: {hex(magic)}")
    dylibs: list[str] = []
    off = 32
    end = 32 + sizeofcmds
    for _ in range(ncmds):
        if off + 8 > end or off + 8 > len(macho_bytes):
            break
        cmd, cmdsize = struct.unpack("<2I", macho_bytes[off : off + 8])
        if cmdsize < 8:
            break
        if cmd in (LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB, LC_REEXPORT_DYLIB) and cmdsize >= 24:
            str_off = struct.unpack("<I", macho_bytes[off + 8 : off + 12])[0]
            if str_off < cmdsize:
                raw = macho_bytes[off + str_off : off + cmdsize].split(b"\x00", 1)[0]
                dylibs.append(raw.decode("utf-8", errors="replace"))
        off += cmdsize
    return dylibs


def inject_load_dylib(macho_bytes: bytes, dylib_path: str = DYLIB_PATH) -> bytes:
    """Safely appends an LC_LOAD_DYLIB load command into free Mach-O header padding."""
    if len(macho_bytes) < 32:
        raise ValueError("Mach-O buffer too small")
    magic, cputype, cpusubtype, filetype, ncmds, sizeofcmds, flags, reserved = struct.unpack(
        "<8I", macho_bytes[:32]
    )
    if magic != MH_MAGIC_64:
        raise ValueError(f"Expected MH_MAGIC_64 (0xfeedfacf), got {hex(magic)}")

    existing = list_loaded_dylibs(macho_bytes)
    if dylib_path in existing:
        return macho_bytes

    # Find smallest non-zero section file offset to ensure we never overwrite data
    min_sect_off = len(macho_bytes)
    off = 32
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack("<2I", macho_bytes[off : off + 8])
        if cmd == LC_SEGMENT_64 and cmdsize >= 72:
            nsects = struct.unpack("<I", macho_bytes[off + 64 : off + 68])[0]
            s_off = off + 72
            for _s in range(nsects):
                if s_off + 52 <= off + cmdsize:
                    sect_off = struct.unpack("<I", macho_bytes[s_off + 48 : s_off + 52])[0]
                    if 0 < sect_off < min_sect_off:
                        min_sect_off = sect_off
                s_off += 80
        off += cmdsize

    name_bytes = dylib_path.encode("utf-8") + b"\x00"
    raw_size = 24 + len(name_bytes)
    cmdsize = (raw_size + 7) & ~7  # 8-byte alignment required by dyld for 64-bit Mach-O
    header_end = 32 + sizeofcmds

    if header_end + cmdsize > min_sect_off:
        raise ValueError(
            f"Insufficient Mach-O header padding: need {cmdsize} bytes, have {min_sect_off - header_end}"
        )

    padding_slice = macho_bytes[header_end : header_end + cmdsize]
    if any(b != 0 for b in padding_slice):
        raise ValueError("Mach-O header padding is not all zeros; refusing to overwrite")

    load_cmd = struct.pack("<6I", LC_LOAD_DYLIB, cmdsize, 24, 0, 0, 0) + name_bytes
    load_cmd = load_cmd.ljust(cmdsize, b"\x00")

    out = bytearray(macho_bytes)
    struct.pack_into(
        "<8I",
        out,
        0,
        magic,
        cputype,
        cpusubtype,
        filetype,
        ncmds + 1,
        sizeofcmds + cmdsize,
        flags,
        reserved,
    )
    out[header_end : header_end + cmdsize] = load_cmd
    return bytes(out)


def patch_info_plist(plist_bytes: bytes, display_name: str = "WazexSunflower") -> bytes:
    """Updates display name, permissions, background modes, ATS, and icon refs while preserving Bundle ID."""
    info = plistlib.loads(plist_bytes)
    info["CFBundleDisplayName"] = display_name

    bg_modes = list(info.get("UIBackgroundModes") or [])
    for mode in ("bluetooth-central", "location", "audio"):
        if mode not in bg_modes:
            bg_modes.append(mode)
    info["UIBackgroundModes"] = bg_modes

    info["NSBluetoothAlwaysUsageDescription"] = (
        "Cho phép WazexSunflower kết nối BLE với màn hình phụ ESP32-S3 để đồng bộ dẫn đường và giao diện chờ."
    )
    info["NSBluetoothPeripheralUsageDescription"] = (
        "Cho phép WazexSunflower giao tiếp Bluetooth với màn hình phụ ESP32-S3."
    )
    info["NSLocalNetworkUsageDescription"] = (
        "Cho phép WazexSunflower truyền bản đồ độ nét cao qua Wi-Fi tới màn hình phụ ESP32-S3 và WazeMod HUD Link."
    )
    info["NSPhotoLibraryUsageDescription"] = (
        "Cho phép chọn ảnh từ thư viện để đặt làm hình nền Theme màn hình chờ ESP32-S3."
    )

    bonjour = list(info.get("NSBonjourServices") or [])
    if "_sunflower._tcp" not in bonjour:
        bonjour.append("_sunflower._tcp")
    info["NSBonjourServices"] = bonjour

    ats = dict(info.get("NSAppTransportSecurity") or {})
    ats["NSAllowsArbitraryLoads"] = True
    ats["NSAllowsLocalNetworking"] = True
    info["NSAppTransportSecurity"] = ats

    # Force SpringBoard to use our PNG sunflower icons instead of Assets.car Waze icon
    info["CFBundleIcons"] = {
        "CFBundlePrimaryIcon": {
            "CFBundleIconFiles": ["AppIcon60x60"],
        }
    }
    info["CFBundleIcons~ipad"] = {
        "CFBundlePrimaryIcon": {
            "CFBundleIconFiles": ["AppIcon60x60", "AppIcon76x76", "AppIcon83.5x83.5"],
        }
    }
    return plistlib.dumps(info, fmt=plistlib.FMT_BINARY)


def generate_app_icons(icon_path: pathlib.Path) -> Dict[str, bytes]:
    """Generates iPhone & iPad AppIcon PNGs from a square sunflower artwork (no alpha)."""
    src = Image.open(icon_path).convert("RGBA")
    # Flatten onto dark background to satisfy iOS AppIcon no-alpha expectation
    bg = Image.new("RGBA", src.size, (26, 26, 36, 255))
    composited = Image.alpha_composite(bg, src).convert("RGB")
    targets = {
        f"{APP_BUNDLE_DIR}/AppIcon60x60@2x.png": 120,
        f"{APP_BUNDLE_DIR}/AppIcon60x60@3x.png": 180,
        f"{APP_BUNDLE_DIR}/AppIcon76x76@2x~ipad.png": 152,
        f"{APP_BUNDLE_DIR}/AppIcon83.5x83.5@2x~ipad.png": 167,
    }
    rendered: Dict[str, bytes] = {}
    for entry_name, px in targets.items():
        resized = composited.resize((px, px), Image.Resampling.LANCZOS)
        buf = io.BytesIO()
        resized.save(buf, format="PNG", optimize=True)
        rendered[entry_name] = buf.getvalue()
    return rendered


def should_strip_entry(name: str) -> bool:
    return "/_CodeSignature/" in name or name.endswith("/_CodeSignature")


def _make_zip_info(arcname: str, mode: int) -> zipfile.ZipInfo:
    zi = zipfile.ZipInfo(arcname)
    zi.compress_type = zipfile.ZIP_DEFLATED
    zi.create_system = 3  # Unix
    zi.external_attr = (mode & 0xFFFF) << 16
    return zi


def patch_ipa(
    input_ipa: pathlib.Path,
    framework_dir: pathlib.Path,
    icon_path: pathlib.Path,
    output_ipa: pathlib.Path,
) -> None:
    if not input_ipa.is_file():
        raise FileNotFoundError(f"Input IPA not found: {input_ipa}")
    fw_bin = framework_dir / "SunflowerESP32"
    if not fw_bin.is_file():
        raise FileNotFoundError(f"Framework binary not found: {fw_bin}")
    if not icon_path.is_file():
        raise FileNotFoundError(f"Icon file not found: {icon_path}")

    icons = generate_app_icons(icon_path)
    replaced_entries: Set[str] = set(icons.keys()) | {EXECUTABLE_ENTRY, INFO_PLIST_ENTRY}
    output_ipa.parent.mkdir(parents=True, exist_ok=True)
    tmp_out = output_ipa.with_suffix(".ipa.tmp")

    with zipfile.ZipFile(input_ipa, "r") as zin, zipfile.ZipFile(
        tmp_out, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6
    ) as zout:
        for item in zin.infolist():
            name = item.filename
            if should_strip_entry(name):
                continue
            if name.startswith(f"{APP_BUNDLE_DIR}/Frameworks/SunflowerESP32.framework/"):
                continue
            if name in replaced_entries:
                if name == EXECUTABLE_ENTRY:
                    patched_bin = inject_load_dylib(zin.read(name), DYLIB_PATH)
                    zout.writestr(item, patched_bin)
                elif name == INFO_PLIST_ENTRY:
                    patched_plist = patch_info_plist(zin.read(name))
                    zout.writestr(item, patched_plist)
                elif name in icons:
                    zout.writestr(item, icons[name])
                continue
            zout.writestr(item, zin.read(name))

        # Ensure any generated icons not present in original IPA are added
        existing_names = set(zin.namelist())
        for icon_entry, icon_bytes in icons.items():
            if icon_entry not in existing_names:
                zout.writestr(_make_zip_info(icon_entry, stat.S_IFREG | 0o644), icon_bytes)

        # Add SunflowerESP32.framework recursively preserving executable bit
        for root, _, files in os.walk(framework_dir):
            root_path = pathlib.Path(root)
            for fname in sorted(files):
                fpath = root_path / fname
                rel = fpath.relative_to(framework_dir).as_posix()
                if "_CodeSignature" in rel.split("/"):
                    continue
                arcname = f"{APP_BUNDLE_DIR}/Frameworks/SunflowerESP32.framework/{rel}"
                mode = stat.S_IFREG | (0o755 if fname == "SunflowerESP32" else 0o644)
                zout.writestr(_make_zip_info(arcname, mode), fpath.read_bytes())

    tmp_out.replace(output_ipa)
    print(f"Created patched IPA: {output_ipa} ({output_ipa.stat().st_size:,} bytes)")


def main() -> int:
    parser = argparse.ArgumentParser(description="Patch WazeMod IPA with SunflowerESP32.framework")
    parser.add_argument("--input-ipa", default="/home/ysiduc/Downloads/11/333.ipa")
    parser.add_argument(
        "--framework",
        default="/home/ysiduc/www/okegoong/testok2/esp32_ios_nav/wazexsunflower_ios/build_out/SunflowerESP32.framework",
    )
    parser.add_argument(
        "--icon",
        default="/home/ysiduc/www/okegoong/testok2/esp32_ios_nav/mobile_app/assets/themes/app_icon.png",
    )
    parser.add_argument("--output-ipa", default="/home/ysiduc/Downloads/11/WazexSunflower_iOS.ipa")
    args = parser.parse_args()
    patch_ipa(
        input_ipa=pathlib.Path(args.input_ipa),
        framework_dir=pathlib.Path(args.framework),
        icon_path=pathlib.Path(args.icon),
        output_ipa=pathlib.Path(args.output_ipa),
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

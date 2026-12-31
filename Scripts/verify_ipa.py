"""Check NovaPlayer's unsigned device build on macOS or Windows, without extracting it."""
import argparse
import plistlib
import stat
import struct
import zipfile
from pathlib import Path, PurePosixPath

APP = "Payload/NovaPlayer.app/"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def check_executable(stream):
    # A simulator on Apple silicon is also arm64. Verify the Mach-O platform too.
    magic, cpu, _, kind, count, size, _, _ = struct.unpack("<8I", stream.read(32))
    require((magic, cpu, kind) == (0xFEEDFACF, 0x0100000C, 2), "Expected a thin arm64 executable")
    require(size <= 16 * 1024 * 1024, "Invalid Mach-O load command size")
    commands = stream.read(size)
    offset = 0
    platform = None
    for _ in range(count):
        command, length = struct.unpack_from("<II", commands, offset)
        require(length >= 8 and offset + length <= len(commands), "Invalid Mach-O load command")
        if command == 0x32:  # LC_BUILD_VERSION
            require(length >= 24, "Incomplete build version")
            platform, = struct.unpack_from("<I", commands, offset + 8)
        offset += length
    require(platform == 2, "Expected iOS device platform, not a simulator")


def verify(path):
    with zipfile.ZipFile(path) as ipa:
        names = ipa.namelist()
        require(len(set(names)) == len(names), "Duplicate archive entries")
        for name in names:
            require((name == "Payload/" or name.startswith(APP)) and ".." not in PurePosixPath(name).parts
                    and "\\" not in name, f"Unexpected archive path: {name}")
            require(not any(part in ("_CodeSignature", "embedded.mobileprovision")
                            or part.endswith((".xctest", ".p12", ".p8", ".pem", ".key"))
                            for part in PurePosixPath(name).parts), f"Unexpected file: {name}")
        info = plistlib.loads(ipa.read(APP + "Info.plist"))
        require(info["CFBundleIdentifier"] == "com.kazeokamali.NovaPlayer", "Unexpected bundle ID")
        require(info["CFBundlePackageType"] == "APPL" and info["CFBundleExecutable"] == "NovaPlayer",
                "Invalid application entry point")
        require(info["CFBundleSupportedPlatforms"] == ["iPhoneOS"] and 1 in info["UIDeviceFamily"],
                "Expected iPhone support")
        if int(info["CFBundleShortVersionString"].split(".")[0]) >= 1:
            require(info.get("CFBundleIcons", {}).get("CFBundlePrimaryIcon", {}).get("CFBundleIconName") == "AppIcon",
                    "Missing primary icon")
            require(ipa.getinfo(APP + "Assets.car").file_size > 0, "Empty asset catalog")
            require(info.get("LSSupportsOpeningDocumentsInPlace") and info.get("UIFileSharingEnabled"),
                    "Files integration disabled")
            types = {t for entry in info.get("CFBundleDocumentTypes", []) for t in entry.get("LSItemContentTypes", [])}
            require({"public.mpeg-4", "org.matroska.mkv"} <= types, "Missing video declarations")
            require("audio" in info.get("UIBackgroundModes", []), "Background audio missing")
        if tuple(map(int, info["CFBundleShortVersionString"].split("."))) >= (1, 1, 0):
            require(b"/pair" in ipa.read(APP + "Transfer.html") and b"/upload" in ipa.read(APP + "Transfer.html"),
                    "Missing Wi-Fi upload page")
            plistlib.loads(ipa.read(APP + "PrivacyInfo.xcprivacy"))
        executable = ipa.getinfo(APP + "NovaPlayer")
        require((executable.external_attr >> 16) & stat.S_IXUSR, "Executable permission missing")
        with ipa.open(executable) as stream:
            check_executable(stream)
        for sample in ("Pattern.mp4", "Tracks.mkv", "External.srt", "External.ass"):
            require(ipa.getinfo(APP + sample).file_size > 0, f"Missing sample: {sample}")
        require(ipa.testzip() is None, "ZIP integrity check failed")
        print(f"Verified NovaPlayer {info['CFBundleShortVersionString']} ({info['CFBundleVersion']}) "
              f"for iPhoneOS arm64, minimum iOS {info['MinimumOSVersion']}, {path.stat().st_size} bytes")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa", type=Path)
    verify(parser.parse_args().ipa)

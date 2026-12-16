"""Assemble the two Mac-built applications and check the archived artifacts."""
from hashlib import sha256
from pathlib import Path
import json
import plistlib
import re
import struct
import subprocess
import tempfile
import zipfile


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def application_version():
    plist = plistlib.loads(Path("Sources/Info.plist").read_bytes())
    version = plist["CFBundleShortVersionString"]
    build = plist["CFBundleVersion"]
    require(re.fullmatch(r"(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)", version)
            and re.fullmatch(r"[1-9]\d*", build), "Version ou numéro de build invalide.")
    return version, build


def verify_mac(archive, version, build):
    with tempfile.TemporaryDirectory(dir=".build") as directory:
        subprocess.run(["ditto", "-x", "-k", archive, directory], check=True)
        app = Path(directory) / "TP85 Tool.app"
        subprocess.run(["codesign", "--verify", "--deep", "--strict", "--verbose", app], check=True)
        contents = app / "Contents"
        plist = plistlib.loads((contents / "Info.plist").read_bytes())
        require((plist["CFBundleShortVersionString"], plist["CFBundleVersion"]) == (version, build),
                "Version macOS incorrecte.")
        binary = contents / "MacOS/TP85Tool"
        for path in [binary, contents / "Frameworks/libusb-1.0.0.dylib"]:
            cpus = subprocess.check_output(["xcrun", "lipo", path, "-archs"], text=True).split()
            require(set(cpus) == {"x86_64", "arm64"}, f"Architectures incomplètes pour {path}.")
            deps = subprocess.check_output(["otool", "-arch", "all", "-L", path], text=True)
            require("/opt/homebrew" not in deps and "/usr/local/" not in deps, "Bibliothèque externe inattendue.")
            details = subprocess.check_output(["xcrun", "vtool", "-show-build", path], text=True)
            require(re.findall(r"minos\s+(\S+)", details) == [plist["LSMinimumSystemVersion"]] * 2,
                    "Version minimale de macOS incohérente.")
        result = subprocess.check_output([binary, "--request"],
                                         input=b'{"action":"validate_wifi","auth":"OPEN","ssid":"Test"}')
        require(json.loads(result)["ok"] is True, "L’application macOS extraite ne fonctionne pas.")


def verify_windows(archive, version, build):
    with zipfile.ZipFile(archive) as release:
        exe = release.read("TP85Tool.exe")
        require(release.testzip() is None, "Archive Windows corrompue.")
    offset = struct.unpack_from("<I", exe, 60)[0]
    require(exe[:2] == b"MZ" and exe[offset:offset+6] == b"PE\0\0\x64\x86" and
            struct.unpack_from("<H", exe, offset + 24 + 68)[0] == 2, "Exécutable Windows x64 graphique attendu.")
    require(f"{version}.{build}".encode("utf-16le") in exe, "Version Windows incorrecte.")
    for name in (b"TP85Tool.dll", b"WebView2Loader.dll", b"Microsoft.Web.WebView2.WinForms.dll", b"Zeroconf.dll"):
        require(name in exe, f"Composant Windows absent ({name.decode()}).")


def package(version, build):
    out = Path("dist") / f"v{version}"
    out.mkdir(parents=True, exist_ok=True)
    mac = out / f"TP85-Tool-{version}-macOS-universal.zip"
    win = out / f"TP85-Tool-{version}-Windows-x64.zip"
    hashes = out / "SHA256SUMS.txt"
    subprocess.run(["ditto", "-c", "-k", "--keepParent", "--norsrc", "--noextattr", "--noacl",
                    "TP85 Tool.app", mac], check=True)
    verify_mac(mac, version, build)
    base = Path(".build/windows")
    with zipfile.ZipFile(win, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        archive.write(base / "TP85Tool.exe", "TP85Tool.exe")
        for name in ("Notices.txt", "Dotnet-LICENSE.TXT", "Dotnet-THIRD-PARTY-NOTICES.TXT",
                     "WebView2-LICENSE.txt", "WebView2-NOTICE.txt", "WindowsDesktop-LICENSE.txt"):
            archive.write(base / "Licences" / name, "Licences/" + name)
    verify_windows(win, version, build)
    hashes.write_text("".join(f"{digest(path)}  {path.name}\n" for path in (mac, win)), encoding="utf-8")
    print(hashes.read_text(), end="", flush=True)
    return mac, win, hashes


if __name__ == "__main__":
    package(*application_version())

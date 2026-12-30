"""Assemble a deterministic source distribution for the iOS archive."""
import argparse
import gzip
import hashlib
import io
import json
from pathlib import Path
import re
import subprocess
import tarfile
import tomllib

ROOT = Path(__file__).resolve().parents[1]
DESKTOP = ROOT.parent / "moth-app"
TARGET = "aarch64-apple-ios"


def tracked(root, *paths):
    result = subprocess.check_output(["git", "ls-files", "-z", "--", *paths], cwd=root)
    return {Path(s.decode()) for s in result.split(b"\0") if s}


def read(root, name):
    path = root / name
    if path.resolve() != path or not path.is_file():
        raise ValueError(f"Missing or linked file: {name}")
    return path.read_bytes()


def project():
    mobile = tracked(ROOT)
    # Include the build and test tools when inspecting a candidate before commit.
    mobile.update(Path(p) for p in (
        "Demo/Privacy.txt", "DISTRIBUTION.md", "scripts/archive.sh", "scripts/source-package.py",
        "tests/locked-sources.py", "tests/native-stamp.py", "tests/terminal-security.sh",
        "tests/TerminalViewSecurityTests.swift", "tests/ScrollbackProfile.swift",
        "tests/scrollback-profile.sh", "tests/RendererProfile.swift",
        "tests/RemoteFileTests.swift", "tests/FilesProviderTests.swift",
        "Demo/Files/Account.swift", "Demo/Files/Provider.swift", "Demo/Files/Info.plist",
        "Demo/Files/Shared.entitlements",
        "Demo/CommandClock.swift", "Demo/RemoteFiles.swift", "Demo/SessionShortcuts.swift",
        "Demo/Widgets/Info.plist", "Demo/Widgets/Widgets.swift",
        "src/live/command.rs", "src/live/forwarding.rs", "src/live/sftp.rs",
    ))
    for name in sorted(mobile):
        if name.parts[0] not in {"Demo", "include", "src", "tests", "swift", "scripts"} and str(name) not in {
            "APP-STORE-EXCEPTION.md", "ARCHITECTURE.md", "Cargo.lock", "Cargo.toml",
            "DISTRIBUTION.md", "LICENSE", "MothSSH.xcodeproj/project.pbxproj",
            "README.md", "build.rs", ".gitignore",
        }:
            raise ValueError(f"Unexpected project file: {name}")
        yield "moth-ssh/" + name.as_posix(), read(ROOT, name)

    shared = tracked(DESKTOP, "Vendor/SwiftTerm/Sources/SwiftTerm", "Moth/Resources/Bell Sounds",
                     "Moth/Resources/Fonts/Nerd-Fonts-Licences")
    shared.update(Path(p) for p in (
        "LICENSE", "NOTICE", "TRADEMARKS", "FONT-PERMISSION", "THIRD-PARTY-NOTICES",
        "Vendor/SwiftTerm/Sources/SwiftTerm/iOS/MetalFrameCapture.swift",
        "Moth/Configuration.swift", "Vendor/SwiftTerm/Package.swift", "Vendor/SwiftTerm/LICENSE",
        "Moth/Resources/Fonts/Wumpus-Licence.txt", "Moth/Resources/Fonts/MothNerdSymbolsMono-Regular.ttf",
    ))
    for face in ("Regular", "Bold", "Italic", "BoldItalic"):
        shared.add(Path(f"Moth/Resources/Fonts/WumpusMonoPro-{face}.ttf"))
    for test in ("TerminalTestHarness", "TerminalPrivacyTests", "HistoryTests", "SelectionTests", "MothSearchTests", "MothAlternateHistoryTests",
                 "DecrqssLimitTests", "ImageAndKittySecurityTests", "ReflowNarrowerBoundsTests",
                 "UntrustedInputLimitsTests"):
        shared.add(Path(f"Vendor/SwiftTerm/Tests/SwiftTermTests/{test}.swift"))
    for name in sorted(shared):
        data = read(DESKTOP, name)
        if name.name == "TerminalProgressBarView.swift":
            # Omit the editor-generated file header. Preserve source line numbering.
            data = re.sub(rb"(?m)^//  Created by [^\n]+$", b"//", data, count=1)
        yield "moth-app/" + name.as_posix(), data


def dependencies(native):
    packages = tomllib.loads((ROOT / "Cargo.lock").read_text())["package"]
    locked = {(p["name"], p["version"]): p["checksum"] for p in packages if "checksum" in p}
    graph = json.loads(subprocess.check_output([
        "cargo", "metadata", "--offline", "--locked", "--filter-platform", TARGET,
        "--no-default-features", "--features", "upstream-mosh", "--format-version", "1",
    ], cwd=ROOT))
    for p in sorted(graph["packages"], key=lambda p: p["id"]):
        if p["id"] == graph["resolve"]["root"]:
            continue
        key = p["name"], p["version"]
        if p["name"] == "mosh-rs" or key not in locked:
            raise ValueError(f"Unexpected dependency: {key}")
        source = Path(p["manifest_path"]).parent
        name = "-".join(key) + ".crate"
        data = read(source.parents[2] / "cache" / source.parent.name, name)
        if hashlib.sha256(data).hexdigest() != locked[key]:
            raise ValueError(f"Cargo checksum mismatch: {name}")
        yield "sources/rust/" + name, data

    script = (ROOT / "scripts/mosh-core.sh").read_text()
    hashes = dict(re.findall(r"^fetch (\S+\.tgz) https://\S+ ([0-9a-f]{64})$", script, re.M))
    if set(hashes) != {"m.tgz", "p37.tgz", "absl.tgz"}:
        raise ValueError("Check the native source list")
    for name, digest in sorted(hashes.items()):
        data = read(native, name)
        if hashlib.sha256(data).hexdigest() != digest:
            raise ValueError(f"Native checksum mismatch: {name}")
        yield "sources/native/" + name, data


def write(archive, name, data):
    path = Path(name)
    if path.is_absolute() or ".." in path.parts or any(ord(c) < 32 for c in name):
        raise ValueError("Invalid package path")
    entry = tarfile.TarInfo("MothSSH/" + name)
    entry.mode = 0o755 if path.suffix == ".sh" else 0o644
    entry.size = len(data)
    archive.addfile(entry, io.BytesIO(data))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("native", type=Path, help="native directory from scripts/archive.sh")
    parser.add_argument("output", type=Path, help="New .tar.gz file outside the source tree")
    args = parser.parse_args()
    output = args.output.resolve()
    if ROOT in output.parents or DESKTOP in output.parents:
        parser.error("Use a destination outside the source trees")
    manifest = []
    with output.open("xb") as raw:
        try:
            with gzip.GzipFile(filename="", fileobj=raw, mode="wb", mtime=0) as compressed:
                with tarfile.open(mode="w|", fileobj=compressed) as archive:
                    for sequence in (project(), dependencies(args.native.resolve())):
                        for name, data in sequence:
                            write(archive, name, data)
                            manifest.append(hashlib.sha256(data).hexdigest() + "  " + name + "\n")
                    write(archive, "SHA256SUMS", "".join(manifest).encode())
        except BaseException:
            output.unlink()
            raise
    print(len(manifest), "source files and dependency archives")


if __name__ == "__main__":
    main()

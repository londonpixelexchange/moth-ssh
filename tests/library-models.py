"""Exercise the keyboard, config importer and server library using a temporary store."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
with tempfile.TemporaryDirectory() as work:
    binary = Path(work) / "library-tests"
    for suite, sources in [
        ("LocationSampleTests", ["LocationSamples"]),
        ("SessionMessageTests", ["Servers", "SessionMessages"]),
        ("RemoteFileTests", ["Servers", "RemoteFiles"]),
        ("BellTests", ["Bells"]),
        ("CursorTests", ["CursorPaint"]),
        ("KeyboardTests", ["Keyboard"]),
        ("ConfigTests", ["Servers", "SSHConfig"]),
        ("LibraryTests", ["Servers", "SSHConfig"]),
        ("BackupTests", ["Servers","Keyboard","Tabs","Backup"]),
        ("TabTests", ["Servers", "Tabs", "CommandClock"]),
    ]:
        subprocess.run(["xcrun", "swiftc", *(f"Demo/{source}.swift" for source in sources),
                        f"tests/{suite}.swift", "-o", binary], cwd=root, check=True)
        subprocess.run([binary], check=True)

    subprocess.run(["xcrun", "swiftc", "-D", "MOTH_FILES", "Demo/RemoteFiles.swift",
                    "Demo/Files/Provider.swift", "tests/FilesProviderTests.swift", "-o", binary],
                   cwd=root, check=True)
    subprocess.run([binary], check=True)

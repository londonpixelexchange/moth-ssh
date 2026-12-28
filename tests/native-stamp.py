"""Exercise the native Mosh build check without downloading dependencies or linking."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
INPUTS = ("src/live/mosh_bridge.cc", "scripts/mosh-core.sh", "scripts/mosh-failures.py")
TARGETS = ("aarch64-apple-darwin", "aarch64-apple-ios", "aarch64-apple-ios-sim")


def main():
    with tempfile.TemporaryDirectory(dir=os.environ["MOTH_SCRATCH"], prefix="slice test ") as directory:
        root = Path(directory)
        for name in INPUTS:
            dest = root / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / name, dest)
        check = root / "check"
        subprocess.run(["rustc", "--edition=2024", ROOT / "build.rs", "-o", check], cwd=root, check=True)
        env = dict(os.environ, MOTH_MOSH_DIR=str(root), CARGO_FEATURE_UPSTREAM_MOSH="1")

        def run(target, valid):
            result = subprocess.run([check], cwd=root, env=dict(env, TARGET=target),
                                    text=True, capture_output=True)
            linked = "cargo:rustc-link-lib=static=mosh_core" in result.stdout
            if (result.returncode == 0) != valid or linked != valid:
                raise RuntimeError(f"Unexpected native archive decision for {target}: {result.stderr}")

        for index, target in enumerate(TARGETS):
            out = root / target
            out.mkdir()
            stamp = out / "inputs.sha256"
            archive = out / "libmosh_core.a"
            archive.write_bytes(b"fixture")
            hashes = [hashlib.sha256((root / p).read_bytes()).hexdigest() for p in (*INPUTS, archive)]
            expected = "\n".join([target, *hashes]) + "\n"
            run(target, False)
            stamp.write_text(expected)
            run(target, True)
            stamp.write_text(expected.replace(target, TARGETS[index-1]))
            run(target, False)
            stamp.write_text(expected)
            for path in [root / p for p in INPUTS] + [archive]:
                original = path.read_bytes()
                path.write_bytes(original + b"changed")
                run(target, False)
                path.write_bytes(original)
            archive.unlink()
            run(target, False)
        print("Native target, archive and source consistency checks passed for three slices")


if __name__ == "__main__":
    main()

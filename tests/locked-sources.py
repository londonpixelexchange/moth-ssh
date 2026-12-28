"""Compare both iOS dependency graphs with local crates.io archives and Cargo.lock."""
from hashlib import file_digest
import json
from pathlib import Path
import subprocess
import tarfile
import tomllib


ROOT = Path(__file__).resolve().parents[1]
REGISTRY = "registry+https://github.com/rust-lang/crates.io-index"


def digest(stream):
    return file_digest(stream, "sha256").hexdigest()


def verify(source, expected):
    # Cargo unpacks registry/src/<registry>/<package> from registry/cache.
    archive = source.parents[2] / "cache" / source.parent.name / (source.name + ".crate")
    if source.is_symlink() or not archive.is_file():
        raise ValueError(f"{source.name}: expected an unpacked registry source and cached archive")
    with archive.open("rb") as raw:
        if digest(raw) != expected:
            raise ValueError(f"{source.name}: archive checksum differs from Cargo.lock")
        raw.seek(0)
        # Inspect the tar stream in place. Never extract or execute its contents.
        files = set()
        with tarfile.open(fileobj=raw, mode="r|gz") as entries:
            for entry in entries:
                if entry.isdir():
                    continue
                path = Path(entry.name)
                if not entry.isfile() or ".." in path.parts or path.parts[:1] != (source.name,):
                    raise ValueError(f"{source.name}: unexpected archive member")
                relative = path.relative_to(source.name)
                if relative in files:
                    raise ValueError(f"{source.name}: duplicate file")
                files.add(relative)
                target = source / relative
                if not target.is_file() or target.resolve() != target.absolute():
                    raise ValueError(f"{source.name}: missing or linked source file {relative}")
                with entries.extractfile(entry) as packed, target.open("rb") as unpacked:
                    if digest(packed) != digest(unpacked):
                        raise ValueError(f"{source.name}: source mismatch in {relative}")
    for target in source.rglob("*"):
        relative = target.relative_to(source)
        if target.is_symlink() or (not target.is_dir() and relative not in files and relative != Path(".cargo-ok")):
            raise ValueError(f"{source.name}: unexpected source file {relative}")
    return len(files)


def main():
    packages = tomllib.loads((ROOT / "Cargo.lock").read_text())["package"]
    locked = {(p["name"], p["version"]): p["checksum"] for p in packages if p.get("source") == REGISTRY}
    checked = {}
    for mode, flags in [("default", []), ("upstream", ["--no-default-features", "--features", "upstream-mosh"])]:
        metadata = json.loads(subprocess.check_output([
            "cargo", "metadata", "--offline", "--locked", "--filter-platform", "aarch64-apple-ios",
            "--format-version", "1", *flags
        ], cwd=ROOT))
        for item in metadata["packages"]:
            if item["id"] == metadata["resolve"]["root"]:
                continue
            key = item["name"], item["version"]
            source = Path(item["manifest_path"]).parent
            if item["source"] != REGISTRY or key not in locked or source.name != "-".join(key):
                raise ValueError(f"{item['name']}: expected a locked crates.io source")
            if source not in checked:
                checked[source] = verify(source, locked[key])
        print(mode, len(metadata["packages"]) - 1, "iOS dependencies checked")
    print(len(checked), "distinct archives and", sum(checked.values()), "source files matched")


if __name__ == "__main__":
    main()

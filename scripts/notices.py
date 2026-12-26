"""Collect application, Rust and SwiftTerm licence texts from local locked dependencies."""
from pathlib import Path
from collections import defaultdict
import argparse
import json
import subprocess

parser = argparse.ArgumentParser()
parser.add_argument("--check", action="store_true", help="Compare the notices without changing them")
parser.add_argument("--upstream-mosh", type=Path, help="Prepared upstream source directory")
parser.add_argument("--output", type=Path, help="Alternative notices destination")
args = parser.parse_args()
features = ["--no-default-features", "--features", "upstream-mosh"] if args.upstream_mosh else []
root = Path(__file__).resolve().parents[1]
metadata = json.loads(subprocess.check_output(["cargo", "metadata", "--offline", "--locked",
    *features, "--filter-platform", "aarch64-apple-ios", "--format-version", "1"], cwd=root))
groups = defaultdict(list)
apache = next((Path(item["manifest_path"]).parent / "LICENSE-APACHE").read_text()
              for item in metadata["packages"] if item["name"] == "serde")
app_terms = (root / "APP-STORE-EXCEPTION.md").read_text().strip()
app_gpl = (root / "LICENSE").read_text().strip()
groups[app_terms + "\n\n" + app_gpl].append("Moth SSH · GPL-3.0-or-later")
for item in sorted(metadata["packages"],key=lambda p:(p["name"],p["version"])):
    if item["id"] == metadata["resolve"]["root"]:
        continue
    directory = Path(item["manifest_path"]).parent
    label = item["name"]+" "+item["version"]
    texts = set()
    for file in directory.iterdir():
        if file.is_file() and file.name.lower().startswith(("license","notice","copying")):
            texts.add(file.read_text().strip())
    if not texts and "Apache-2.0" in item["license"]:
        texts.add(apache.strip())
    if not texts:
        raise SystemExit("Missing licence for "+label)
    for text in sorted(texts):
        groups[text].append(label)

if args.upstream_mosh:
    src = args.upstream_mosh / "mosh-1.4.0"
    for filename in ("COPYING", "COPYING.iOS"):
        groups[(src / filename).read_text().strip()].append("Mosh 1.4.0")
    ocb = (src / "src/crypto/ocb_internal.cc").read_text().splitlines()
    groups["\n".join(line[2:] for line in ocb[3:17])].append("Mosh 1.4.0 · OCB")
    groups[(args.upstream_mosh / "protobuf-3.21.12/LICENSE").read_text().strip()].append("Protobuf Lite 3.21.12")

swift = root.parent/"moth-app/Vendor/SwiftTerm/LICENSE"
groups[swift.read_text().strip()].append("SwiftTerm")
notices = [{"components":", ".join(packages),"text":text} for text,packages in groups.items()]
path = args.output or root/"Demo/SoftwareNotices.json"
output = (json.dumps(notices,ensure_ascii=False,indent=2)+"\n").encode()
if args.check:
    if path.read_bytes() != output:
        raise SystemExit("Software notices differ from the locked dependencies")
else:
    path.write_bytes(output)
print(len(notices),"distinct licence and notice texts")

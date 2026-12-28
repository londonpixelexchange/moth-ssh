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
if args.upstream_mosh and any(p["name"] == "mosh-rs" for p in metadata["packages"]):
    raise SystemExit("Unexpected mosh-rs dependency in native notices")
groups[(root / "DISTRIBUTION.md").read_text().strip()].append("Moth SSH · Source and assets")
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
    first = ocb.index("/ Copyright (c) 2012 Ted Krovetz.")
    last = ocb.index("/ OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.", first)
    groups["\n".join(line[2:] for line in ocb[first:last+1])].append("Mosh 1.4.0 · OCB")
    for directory, label in (
        ("protobuf-37.1", "Protobuf Lite 37.1"),
        ("protobuf-37.1/third_party/utf8_range", "utf8_range"),
        ("abseil-cpp-20250814.1", "Abseil 20250814.1"),
    ):
        groups[(args.upstream_mosh / directory / "LICENSE").read_text().strip()].append(label)

desktop = root.parent / "moth-app"
fonts = desktop / "Moth/Resources/Fonts"
for path, label in (
    (desktop / "TRADEMARKS", "Moth"),
    (root / "Demo/Theme-Notices.txt", "GitHub Colorblind"),
    (fonts / "Wumpus-Licence.txt", "Wumpus Mono Pro"),
    (root / "Demo/Fonts/IBM-Plex-Mono-LICENSE.txt", "IBM Plex Mono"),
    (root / "Demo/Fonts/JetBrainsMono-LICENSE.txt", "JetBrains Mono"),
    (root / "Demo/Fonts/Monaspace-LICENSE.txt", "Monaspace"),
):
    groups[path.read_text().strip()].append(label)
nerd = fonts / "Nerd-Fonts-Licences"
for path in sorted(nerd.rglob("*")):
    if path.is_file() and path.name.startswith(("LICENSE", "OFL.txt", "Nerd-Fonts-LICENSE", "SOURCE.txt")):
        label = "Moth Nerd Symbols Mono"
        if path.parent != nerd:
            label += " · " + path.parent.name
        groups[path.read_text().strip()].append(label)

swift = desktop / "Vendor/SwiftTerm/LICENSE"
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

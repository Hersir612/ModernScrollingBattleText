"""Reproducible release files, built exclusively from the tracked addon tree."""
import hashlib
import re
import sys
import zipfile
from pathlib import Path
from xml.etree import ElementTree as ET

RUS = "Scripts/Locales/rus.lua"
DESC = "AddonDesc.(UIAddon).xdb"


def formats(version):
    return [
        (f"ModernScrollingBattleText-{version}.zip", "ModernScrollingBattleText/", "cp1251"),
        (f"ModernScrollingBattleText-{version}-utf8.zip", "ModernScrollingBattleText/", "utf8"),
        ("ModernScrollingBattleText.pak", "Mods/Addons/ModernScrollingBattleText/", "cp1251"),
    ]


def build(root, out, tag):
    if not re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", tag):
        raise ValueError("Invalid version")
    version = tag[1:]
    src = root / "src/ModernScrollingBattleText"
    files = {p.relative_to(src).as_posix(): p.read_bytes() for p in src.rglob("*") if p.is_file()}
    # Old drag label is unused since LibMovers. Match the editor release export.
    files.pop("Widgets/Scroll/HandleLabel.(WidgetTextView).xdb", None)
    desc = ET.fromstring(files[DESC])
    if not (desc.findtext("Version") == desc.findtext("userAddonInfo/version") == version
            and f'local VERSION = "{version}"'.encode() in files["Scripts/Globals.lua"]):
        raise ValueError("Source version does not match tag")
    out.mkdir(parents=True, exist_ok=True)
    sums = {}
    for filename, prefix, encoding in formats(version):
        archive = out / filename
        data = dict(files)
        data[RUS] = files[RUS].decode("utf8").encode(encoding)
        data["addon-manifest.json"] = (root / "addon-manifest.json").read_bytes()
        with zipfile.ZipFile(archive, "w") as z:
            for path, content in sorted(data.items()):
                z.writestr(zipfile.ZipInfo(prefix + path), content)
        with zipfile.ZipFile(archive) as z:
            if z.namelist() != [prefix + k for k in sorted(data)] or any(
                z.read(prefix + k) != v for k, v in data.items()
            ):
                raise ValueError("Archive mismatch")
        sums[filename] = hashlib.sha256(archive.read_bytes()).hexdigest()
    (out / "SHA256SUMS").write_text("".join(f"{h}  {n}\n" for n,h in sums.items()))
    return sums


if __name__ == "__main__":
    build(Path.cwd(), Path("dist"), sys.argv[1])

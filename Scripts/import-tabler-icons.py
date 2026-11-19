"""Copies the Tabler icon font and a catalog of its outline icons into the application.

Usage: python3 -I Scripts/import-tabler-icons.py <@tabler/icons package directory> <@tabler/icons-webfont package directory>

Both directories are unpacked npm packages of the same version, for example from
`npm pack @tabler/icons @tabler/icons-webfont`. The catalog lists, for each outline
icon, its name, its code point in the font, its category and its tags.
"""
import json
import pathlib
import shutil
import sys

icons_package = pathlib.Path(sys.argv[1])
webfont_package = pathlib.Path(sys.argv[2])
destination = pathlib.Path(__file__).resolve().parent.parent / "Sources/LikeButtonMacOS/Resources/TablerIcons"
destination.mkdir(parents=True, exist_ok=True)

icons = json.loads((icons_package / "icons.json").read_text())
version = json.loads((icons_package / "package.json").read_text())["version"]
catalog = []
for name, icon in sorted(icons.items()):
    outline = icon.get("styles", {}).get("outline")
    if not outline:
        continue
    tags = [str(tag) for tag in icon.get("tags", [])]
    catalog.append([name, int(outline["unicode"], 16), icon.get("category", ""), " ".join(tags)])

(destination / "tabler-icons.json").write_text(
    json.dumps({"version": version, "icons": catalog}, ensure_ascii=False, separators=(",", ":"))
)
shutil.copyfile(webfont_package / "dist/fonts/tabler-icons.ttf", destination / "tabler-icons.ttf")
shutil.copyfile(webfont_package / "LICENSE", destination / "LICENSE")
print(f"Tabler Icons {version}: {len(catalog)} outline icons")

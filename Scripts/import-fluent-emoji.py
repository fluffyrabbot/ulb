"""Copies the animals of Fluent UI Emoji, in its High Contrast style, into the application.

Usage: python3 -I Scripts/import-fluent-emoji.py <checkout of microsoft/fluentui-emoji> <commit>

The checkout holds `LICENSE` and, for each emoji, `assets/<name>/metadata.json` and
`assets/<name>/High Contrast/<name>_high_contrast.svg`; only the folders of the emoji
listed below need be there. The commit is recorded beside the pictures.

Each picture is written as the shapes it fills, every shape as SVG path data of
absolute `M`, `L`, `C` and `Z` commands in the picture's square of 32 units, with
whether it is filled by the even-odd rule. That is all a platform needs to draw one.
"""
import json
import pathlib
import re
import shutil
import sys
import xml.etree.ElementTree as ElementTree

# The name each picture is given here, and the emoji whose picture it is.
ICONS = [
    ("cat", "🐱"), ("dog", "🐶"), ("rabbit", "🐰"), ("fox", "🦊"), ("bear", "🐻"), ("panda", "🐼"), ("frog", "🐸"),
    ("owl", "🦉"), ("monkey", "🐵"), ("unicorn", "🦄"), ("goat", "🐐"), ("snake", "🐍"), ("raccoon", "🦝"), ("wolf", "🐺"),
    ("lion", "🦁"), ("tiger", "🐯"), ("penguin", "🐧"), ("shark", "🦈"), ("pig", "🐷"), ("cow", "🐮"), ("horse", "🐴"),
    ("mouse", "🐭"), ("hamster", "🐹"), ("koala", "🐨"), ("sloth", "🦥"), ("otter", "🦦"), ("hedgehog", "🦔"), ("bee", "🐝"),
    ("turtle", "🐢"), ("octopus", "🐙"), ("whale", "🐳"), ("dolphin", "🐬"), ("duck", "🦆"), ("chicken", "🐔"), ("bat", "🦇"),
    ("rat", "🐀"), ("skunk", "🦨"), ("dinosaur", "🦖"), ("dragon", "🐉"), ("crab", "🦀"), ("sheep", "🐑"), ("elephant", "🐘"),
    ("fish", "🐟"),
]
# The spider and the deer are left to Tabler: their pictures here are drawn with
# strokes and a mask, which a shape that is only filled cannot say.
NAME_PREFIX = "fluent-"
SIDE = 32
INK = "#212121"
SVG = "{http://www.w3.org/2000/svg}"

NUMBER = re.compile(r"[-+]?(?:\d*\.\d+|\d+\.?)(?:[eE][-+]?\d+)?")
TOKEN = re.compile(r"[A-Za-z]|" + NUMBER.pattern)
ARGUMENT_COUNT = {"M": 2, "L": 2, "H": 1, "V": 1, "C": 6, "S": 4, "Q": 4, "T": 2, "Z": 0}


def plain(emoji):
    """An emoji without the selector that asks for its coloured form."""
    return emoji.replace("️", "")


def written(value):
    """A number to three decimal places, without zeros it does not need."""
    text = f"{round(value, 3):.3f}".rstrip("0").rstrip(".")
    return "0" if text in ("-0", "") else text


def absolute_path(data):
    """Path data rewritten with absolute M, L, C and Z commands only."""
    tokens = TOKEN.findall(data)
    commands = []
    position = 0
    current = (0.0, 0.0)
    start = (0.0, 0.0)
    previous_command = ""
    previous_control = None
    command = ""
    while position < len(tokens):
        if tokens[position].isalpha():
            command = tokens[position]
            position += 1
        elif command in ("M", "m"):
            # Further pairs after a move are lines.
            command = "L" if command == "M" else "l"
        elif not command or command in ("Z", "z"):
            raise ValueError(f"a number where a command was expected in {data[:40]!r}")
        kind = command.upper()
        if kind not in ARGUMENT_COUNT:
            raise ValueError(f"the command {command!r} is not read")
        count = ARGUMENT_COUNT[kind]
        arguments = [float(token) for token in tokens[position:position + count]]
        if len(arguments) != count:
            raise ValueError(f"too few numbers for {command!r}")
        position += count
        relative = command.islower()

        def point(x, y):
            return (current[0] + x, current[1] + y) if relative else (x, y)

        control = None
        if kind == "M":
            current = start = point(*arguments)
            commands.append(("M", [current]))
        elif kind == "L":
            current = point(*arguments)
            commands.append(("L", [current]))
        elif kind == "H":
            current = (current[0] + arguments[0] if relative else arguments[0], current[1])
            commands.append(("L", [current]))
        elif kind == "V":
            current = (current[0], current[1] + arguments[0] if relative else arguments[0])
            commands.append(("L", [current]))
        elif kind in ("C", "S"):
            if kind == "C":
                first, second, end = point(*arguments[0:2]), point(*arguments[2:4]), point(*arguments[4:6])
            else:
                reflected = previous_control if previous_command in ("C", "S") else None
                first = (2 * current[0] - reflected[0], 2 * current[1] - reflected[1]) if reflected else current
                second, end = point(*arguments[0:2]), point(*arguments[2:4])
            commands.append(("C", [first, second, end]))
            control, current = second, end
        elif kind in ("Q", "T"):
            if kind == "Q":
                quadratic, end = point(*arguments[0:2]), point(*arguments[2:4])
            else:
                reflected = previous_control if previous_command in ("Q", "T") else None
                quadratic = (2 * current[0] - reflected[0], 2 * current[1] - reflected[1]) if reflected else current
                end = point(*arguments)
            # The cubic curve that is the same as a quadratic one.
            first = (current[0] + 2 / 3 * (quadratic[0] - current[0]), current[1] + 2 / 3 * (quadratic[1] - current[1]))
            second = (end[0] + 2 / 3 * (quadratic[0] - end[0]), end[1] + 2 / 3 * (quadratic[1] - end[1]))
            commands.append(("C", [first, second, end]))
            control, current = quadratic, end
        else:
            commands.append(("Z", []))
            current = start
        previous_command, previous_control = kind, control
    if not commands or commands[0][0] != "M":
        raise ValueError(f"path data that does not begin with a move: {data[:40]!r}")
    return " ".join(" ".join([name] + [f"{written(x)} {written(y)}" for x, y in points]) for name, points in commands)


def shapes(file):
    """The shapes a picture fills: for each, whether by the even-odd rule, and its path data."""
    root = ElementTree.parse(file).getroot()
    if root.get("viewBox") != f"0 0 {SIDE} {SIDE}":
        raise ValueError(f"{file}: a square of {root.get('viewBox')!r}, not of {SIDE} units")
    found = []

    def read(element):
        tag = element.tag.removeprefix(SVG)
        if tag in ("defs", "clipPath"):
            # A picture is clipped only to its own square.
            return
        if tag == "path":
            if element.get("fill") != INK or element.get("stroke") is not None or element.get("transform") is not None:
                raise ValueError(f"{file}: a path that is not plainly filled with {INK}")
            found.append([element.get("fill-rule", "nonzero") == "evenodd", absolute_path(element.get("d", ""))])
        elif tag not in ("svg", "g"):
            raise ValueError(f"{file}: an element this does not read, {tag}")
        elif element.get("transform") is not None:
            raise ValueError(f"{file}: a group that is transformed")
        for child in element:
            read(child)

    read(root)
    if not found:
        raise ValueError(f"{file}: no shape")
    return found


checkout = pathlib.Path(sys.argv[1])
commit = sys.argv[2]
if not re.fullmatch(r"[0-9a-f]{40}", commit):
    raise SystemExit("The commit is given as its forty hexadecimal digits.")
destination = pathlib.Path(__file__).resolve().parent.parent / "Sources/LikeButtonCore/Resources/FluentEmoji"
destination.mkdir(parents=True, exist_ok=True)

folders = {}
for metadata_file in sorted((checkout / "assets").glob("*/metadata.json")):
    metadata = json.loads(metadata_file.read_text())
    folders[plain(metadata["glyph"])] = (metadata_file.parent, metadata)

catalog = []
for name, emoji in ICONS:
    if plain(emoji) not in folders:
        raise SystemExit(f"The checkout has no picture of {emoji}.")
    folder, metadata = folders[plain(emoji)]
    pictures = sorted((folder / "High Contrast").glob("*.svg"))
    if len(pictures) != 1:
        raise SystemExit(f"{folder}: one High Contrast picture was expected, and there are {len(pictures)}.")
    words = [metadata.get("cldr", "")] + [str(keyword) for keyword in metadata.get("keywords", [])]
    tags = " ".join(dict.fromkeys(word.lower() for word in words if word))
    catalog.append([NAME_PREFIX + name, plain(emoji), tags, shapes(pictures[0])])

(destination / "fluent-emoji.json").write_text(
    json.dumps(
        {"source": "https://github.com/microsoft/fluentui-emoji", "commit": commit, "style": "High Contrast", "side": SIDE, "icons": catalog},
        ensure_ascii=False, separators=(",", ":"),
    )
)
shutil.copyfile(checkout / "LICENSE", destination / "LICENSE")
print(f"Fluent UI Emoji {commit[:12]}: {len(catalog)} pictures, {sum(len(icon[3]) for icon in catalog)} shapes")

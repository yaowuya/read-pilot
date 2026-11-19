"""Generate the 阅读 launcher family from a single authored book silhouette.

Requires only Pillow. The former raster pack in assets/branding/source is
archival; it is not an input to generation.
"""

from __future__ import annotations

import argparse
import json
import shutil
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path

from PIL import Image, ImageDraw

COBALT = "#1F53EE"
PAPER = "#FFFDF7"
MASKABLE_MARK_SCALE = 0.84
ADAPTIVE_MARK_SCALE = 0.64
WINDOWS_ICON_SIZES = (16, 24, 32, 48, 64, 128, 256)

# Coordinates on a 1000-unit square. Single-point segments are straight cuts;
# triples are cubic Béziers. The raised right page suggests a page in motion,
# while a generous blue cleft defines the spine even at favicon size.
Point = tuple[float, float]
BOOK_START: Point = (155, 310)
BOOK_SEGMENTS: tuple[tuple[Point, ...], ...] = (
    ((155, 295), (164, 285), (179, 283)),
    ((288, 273), (384, 310), (455, 356)),
    ((464, 362), (468, 369), (468, 379)),
    ((468, 552),),
    ((468, 574), (480, 589), (501, 602)),
    ((521, 589), (532, 574), (532, 551)),
    ((532, 357),),
    ((532, 345), (537, 336), (547, 330)),
    ((621, 282), (701, 244), (778, 213)),
    ((788, 209), (797, 211), (804, 218)),
    ((837, 252),),
    ((842, 257), (845, 263), (845, 270)),
    ((845, 626),),
    ((845, 639), (838, 647), (825, 649)),
    ((701, 665), (599, 702), (522, 758)),
    ((508, 768), (495, 769), (481, 760)),
    ((398, 707), (296, 670), (178, 668)),
    ((163, 668), (155, 659), (155, 645)),
)


def _book_outline() -> list[Point]:
    points = [BOOK_START]
    for segment in BOOK_SEGMENTS:
        if len(segment) == 1:
            points.extend(segment)
            continue
        anchors = (points[-1], *segment)
        for step in range(1, 33):
            t = step / 32
            u = 1 - t
            weights = (u**3, 3 * u**2 * t, 3 * u * t**2, t**3)
            x, y = (
                sum(weight * value for weight, value in zip(weights, axis))
                for axis in zip(*anchors)
            )
            points.append((x, y))
    return points


BOOK_OUTLINE = _book_outline()


def _book_mask(size: int, scale: float) -> Image.Image:
    if size <= 0:
        raise ValueError("size must be positive")
    # Antialias the geometry once per requested size without resampling a
    # colored tile or baking extra inset into the platform layers.
    resolution = max(1024, size * 4)
    mask = Image.new("L", (resolution, resolution))
    ImageDraw.Draw(mask).polygon(
        [
            (
                (0.5 + (x / 1000 - 0.5) * scale) * resolution - 0.5,
                (0.5 + (y / 1000 - 0.5) * scale) * resolution - 0.5,
            )
            for x, y in BOOK_OUTLINE
        ],
        fill=255,
    )
    return mask.resize((size, size), Image.Resampling.LANCZOS)


def _tile(size: int, scale: float) -> Image.Image:
    mark = _book_mask(size, scale)
    tile = Image.new("RGBA", mark.size, COBALT)
    tile.paste(PAPER, mask=mark)
    return tile


def generate_icon(size: int) -> Image.Image:
    """Render the full-bleed tile; the launcher applies any corner mask."""
    return _tile(size, 1.0)


def generate_maskable_icon(size: int) -> Image.Image:
    """Keep the entire mark inside the PWA central 80%-diameter circle."""
    return _tile(size, MASKABLE_MARK_SCALE)


def _adaptive_layer(size: int, fill: str) -> Image.Image:
    # Android's 108dp layer has a guaranteed 66dp-diameter safe circle.
    mask = _book_mask(size, ADAPTIVE_MARK_SCALE)
    layer = Image.new("RGBA", mask.size, fill)
    layer.putalpha(mask)
    return layer


def generate_adaptive_foreground(size: int = 432) -> Image.Image:
    return _adaptive_layer(size, PAPER)


def generate_monochrome_foreground(size: int = 432) -> Image.Image:
    """Use exactly the same alpha geometry for the OS-tinted icon."""
    return _adaptive_layer(size, "#FFFFFF")


def _round_icon(size: int) -> Image.Image:
    icon = generate_icon(size)
    resolution = size * 4
    mask = Image.new("L", (resolution, resolution))
    ImageDraw.Draw(mask).ellipse((0, 0, resolution - 1, resolution - 1), fill=255)
    icon.putalpha(mask.resize((size, size), Image.Resampling.LANCZOS))
    return icon


def _save(image: Image.Image, path: Path, *, opaque: bool = False) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    image = image.convert("RGB") if opaque else image
    image.save(path, optimize=True)
    return path


def _ios_app_icon_sizes(directory: Path) -> dict[str, int]:
    metadata_path = directory / "Contents.json"
    metadata = json.loads(metadata_path.read_text(encoding="utf-8"))
    sizes: dict[str, int] = {}
    for entry in metadata["images"]:
        filename = entry.get("filename")
        if not filename:
            continue
        if (
            not isinstance(filename, str)
            or "/" in filename
            or "\\" in filename
            or ":" in filename
            or not filename.endswith(".png")
        ):
            raise ValueError(f"Expected an iOS icon PNG filename, not a path: {filename}")
        scale = float(entry["scale"].removesuffix("x"))
        width, height = (
            round(float(value) * scale) for value in entry["size"].split("x")
        )
        if width != height or width <= 0:
            raise ValueError(f"Expected positive square iOS icon metadata: {entry}")
        existing = sizes.get(filename)
        if existing is not None and existing != width:
            raise ValueError(f"Conflicting iOS icon metadata for {filename}")
        sizes[filename] = width
    return sizes


def _launcher_colors_xml(path: Path) -> str:
    """Update only launcher colors, preserving other values and XML comments."""
    if path.exists():
        parser = ET.XMLParser(target=ET.TreeBuilder(insert_comments=True))
        resources = ET.fromstring(path.read_text(encoding="utf-8"), parser=parser)
        if resources.tag != "resources":
            raise ValueError(f"Expected Android resources XML: {path}")
    else:
        resources = ET.Element("resources")
    # Keep both existing resource IDs; identical stops render the flat cobalt plate.
    for name in ("ic_launcher_background_top", "ic_launcher_background_bottom"):
        matches = resources.findall(f"color[@name='{name}']")
        if len(matches) > 1:
            raise ValueError(f"Duplicate launcher color: {name}")
        entry = matches[0] if matches else ET.SubElement(resources, "color", name=name)
        entry.text = COBALT
    ET.indent(resources, space="    ")
    return (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        + ET.tostring(resources, encoding="unicode")
        + "\n"
    )


def _save_xml(path: Path, contents: str) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    # Use canonical LF bytes even when generated on Windows.
    path.write_bytes(contents.encode("utf-8"))
    return path


def _write_android_layers(android_res: Path, colors_xml: str) -> list[Path]:
    colors = _save_xml(android_res / "values/colors.xml", colors_xml)
    background = _save_xml(
        android_res / "drawable/ic_launcher_background.xml",
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<shape xmlns:android="http://schemas.android.com/apk/res/android" '
        'android:shape="rectangle">\n'
        "    <gradient\n"
        '        android:angle="270"\n'
        '        android:startColor="@color/ic_launcher_background_top"\n'
        '        android:endColor="@color/ic_launcher_background_bottom" />\n'
        "</shape>\n",
    )

    written = [colors, background]
    for version in (26, 33):
        version_xml = (
            '<?xml version="1.0" encoding="utf-8"?>\n'
            '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
            '    <background android:drawable="@drawable/ic_launcher_background" />\n'
            '    <foreground android:drawable="@drawable/ic_launcher_foreground" />\n'
        )
        if version == 33:
            version_xml += '    <monochrome android:drawable="@drawable/ic_launcher_monochrome" />\n'
        version_xml += "</adaptive-icon>\n"
        for name in ("ic_launcher.xml", "ic_launcher_round.xml"):
            path = android_res / f"mipmap-anydpi-v{version}" / name
            written.append(_save_xml(path, version_xml))
    return written


def write_all_assets(project_root: Path) -> list[Path]:
    project_root = project_root.resolve()
    # Validate metadata before writing anything so malformed settings cannot
    # leave the platform icon family partially updated.
    ios_directory = project_root / "ios/Runner/Assets.xcassets/AppIcon.appiconset"
    ios_sizes = _ios_app_icon_sizes(ios_directory)
    android_res = project_root / "android/app/src/main/res"
    colors_xml = _launcher_colors_xml(android_res / "values/colors.xml")

    branding = project_root / "assets/branding"
    written = [
        _save(generate_icon(1024), branding / "icon-master.png", opaque=True),
        _save(generate_icon(32), branding / "icon-32.png"),
        _save(generate_icon(16), branding / "icon-16.png"),
    ]

    web_targets = {
        "favicon.png": generate_icon(16),
        "icons/Icon-192.png": generate_icon(192),
        "icons/Icon-512.png": generate_icon(512),
        "icons/Icon-maskable-192.png": generate_maskable_icon(192),
        "icons/Icon-maskable-512.png": generate_maskable_icon(512),
    }
    for relative, image in web_targets.items():
        written.append(_save(image, project_root / "web" / relative))

    android_sizes = {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}
    for density, size in android_sizes.items():
        directory = android_res / f"mipmap-{density}"
        written.append(_save(generate_icon(size), directory / "ic_launcher.png"))
        written.append(_save(_round_icon(size), directory / "ic_launcher_round.png"))
    written.extend((
        _save(generate_adaptive_foreground(), android_res / "drawable-nodpi/ic_launcher_foreground.png"),
        _save(generate_monochrome_foreground(), android_res / "drawable-nodpi/ic_launcher_monochrome.png"),
    ))
    written.extend(_write_android_layers(android_res, colors_xml))

    for filename, size in sorted(ios_sizes.items()):
        written.append(_save(generate_icon(size), ios_directory / filename, opaque=True))

    # Use the same per-size render as the PNGs, especially at 16 and 24px.
    windows_icon = project_root / "windows/runner/resources/app_icon.ico"
    windows_icon.parent.mkdir(parents=True, exist_ok=True)
    frames = [generate_icon(size) for size in WINDOWS_ICON_SIZES]
    frames[-1].save(
        windows_icon, format="ICO", sizes=[frame.size for frame in frames], append_images=frames[:-1]
    )
    written.append(windows_icon)
    return written


def _matches_output(actual: Path, expected: Path) -> bool:
    if not actual.is_file():
        return False
    if actual.suffix == ".xml":
        # Git may normalize line endings on checkout; all XML content must match.
        return actual.read_text(encoding="utf-8") == expected.read_text(encoding="utf-8")
    return actual.read_bytes() == expected.read_bytes()


def check_assets(project_root: Path) -> None:
    """Verify all generated images and XML without changing the app."""
    project_root = project_root.resolve()
    with tempfile.TemporaryDirectory() as directory:
        expected_root = Path(directory)
        # Reuse the existing catalog and shared Android colors in the temp copy.
        for relative in (
            Path("ios/Runner/Assets.xcassets/AppIcon.appiconset/Contents.json"),
            Path("android/app/src/main/res/values/colors.xml"),
        ):
            source = project_root / relative
            if source.is_file():
                destination = expected_root / relative
                destination.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(source, destination)
        expected_paths = write_all_assets(expected_root)
        for expected in expected_paths:
            actual = project_root / expected.relative_to(expected_root)
            if not _matches_output(actual, expected):
                raise SystemExit(f"Missing or stale launcher asset: {actual}")
    print(f"Verified all {len(expected_paths)} launcher assets against canonical geometry.")


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Generate 阅读 launcher icons from the canonical folded-book silhouette."
    )
    parser.add_argument(
        "--check", action="store_true", help="validate every generated launcher file"
    )
    parser.add_argument(
        "--root", type=Path, default=Path(__file__).resolve().parents[1]
    )
    args = parser.parse_args()
    if args.check:
        check_assets(args.root)
    else:
        paths = write_all_assets(args.root)
        print(f"Generated {len(paths)} 阅读 launcher assets.")


if __name__ == "__main__":
    main()

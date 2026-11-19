import hashlib
import importlib.util
import json
import math
import shutil
import tempfile
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
IOS_APPICON = Path("ios/Runner/Assets.xcassets/AppIcon.appiconset")
IOS_LAUNCH = Path("ios/Runner/Assets.xcassets/LaunchImage.imageset")
ANDROID_RES = Path("android/app/src/main/res")
WINDOWS_ICON = Path("windows/runner/resources/app_icon.ico")
ARCHIVED_ART = Path("assets/branding/source")
ANDROID_NS = "{http://schemas.android.com/apk/res/android}"

COBALT = (31, 83, 238)
PAPER = (255, 253, 247)
WHITE = (255, 255, 255)
ANDROID_SIZES = {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}
ICO_SIZES = {(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)}
LAUNCH_HASHES = {
    "LaunchImage.png": "f3fc1421fabab01590e273e635fb9ca09cdffab4d285d3f0a510c4c3ccc7f029",
    "LaunchImage@2x.png": "5f05b8eaa13c3200511be309769b11339be4d74a1f8cca54faf5f5689268cd42",
    "LaunchImage@3x.png": "2aa97d58d0b12cdbb8aa2c9ef54a2c4452eb7023a4d3a58240d0fe4fcfbbcb8f",
}


def load_generator():
    spec = importlib.util.spec_from_file_location(
        "brand_generator", ROOT / "tool/generate_brand_assets.py"
    )
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _mark_points(image, *, threshold=8):
    # Red spans 31..255 across the two colors and is the strongest discriminator.
    return _points_above(image.getchannel("R"), COBALT[0] + threshold)


def _points_above(channel, threshold):
    width = channel.width
    return [
        (index % width, index // width)
        for index, value in enumerate(channel.getdata())
        if value >= threshold
    ]


def _radius(points, size):
    center = (size - 1) / 2
    return max(math.hypot(x - center, y - center) for x, y in points) / size


def _metadata_sizes(root):
    path = root / IOS_APPICON / "Contents.json"
    sizes = {}
    for entry in json.loads(path.read_text(encoding="utf-8"))["images"]:
        if entry.get("filename"):
            scale = float(entry["scale"].removesuffix("x"))
            sizes[entry["filename"]] = tuple(
                round(float(value) * scale) for value in entry["size"].split("x")
            )
    return sizes


def _prepare_generation_root(target):
    appicon = target / IOS_APPICON
    appicon.mkdir(parents=True)
    shutil.copyfile(ROOT / IOS_APPICON / "Contents.json", appicon / "Contents.json")
    launch = target / IOS_LAUNCH
    launch.mkdir()
    for filename in LAUNCH_HASHES:
        shutil.copyfile(ROOT / IOS_LAUNCH / filename, launch / filename)


def _file_hashes(paths, root):
    return {
        path.relative_to(root): hashlib.sha256(path.read_bytes()).hexdigest()
        for path in paths
    }


def _tree_hashes(root):
    return _file_hashes((path for path in root.rglob("*") if path.is_file()), root)


def _expected_png_sizes():
    sizes = {
        Path("assets/branding/icon-master.png"): (1024, 1024),
        Path("assets/branding/icon-32.png"): (32, 32),
        Path("assets/branding/icon-16.png"): (16, 16),
        Path("web/favicon.png"): (16, 16),
        ANDROID_RES / "drawable-nodpi/ic_launcher_foreground.png": (432, 432),
        ANDROID_RES / "drawable-nodpi/ic_launcher_monochrome.png": (432, 432),
    }
    manifest = json.loads((ROOT / "web/manifest.json").read_text(encoding="utf-8"))
    for entry in manifest["icons"]:
        sizes[Path("web") / entry["src"]] = tuple(map(int, entry["sizes"].split("x")))
    for density, size in ANDROID_SIZES.items():
        for name in ("ic_launcher.png", "ic_launcher_round.png"):
            sizes[ANDROID_RES / f"mipmap-{density}" / name] = (size, size)
    for filename, size in _metadata_sizes(ROOT).items():
        sizes[IOS_APPICON / filename] = size
    return sizes


def _expected_generated_paths():
    paths = set(_expected_png_sizes()) | {
        ANDROID_RES / "values/colors.xml",
        ANDROID_RES / "drawable/ic_launcher_background.xml",
        WINDOWS_ICON,
    }
    paths.update(
        ANDROID_RES / f"mipmap-anydpi-v{version}" / name
        for version in (26, 33)
        for name in ("ic_launcher.xml", "ic_launcher_round.xml")
    )
    return paths


class BrandAssetsTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.generator = load_generator()

    def assertFlatTile(self, image):
        rgba = image.convert("RGBA")
        self.assertEqual(rgba.getextrema()[3], (255, 255))
        for x in (0, rgba.width - 1):
            for y in (0, rgba.height - 1):
                self.assertEqual(rgba.getpixel((x, y)), (*COBALT, 255))

    def test_master_has_flat_cobalt_and_an_asymmetric_folded_book(self):
        icon = self.generator.generate_icon(1024)
        self.assertFlatTile(icon)
        # Left/right pages, deep cut through the spine, and the lower join.
        for xy in ((0.30, 0.50), (0.70, 0.50), (0.50, 0.72), (0.78, 0.23)):
            with self.subTest(paper=xy):
                self.assertEqual(icon.getpixel(tuple(round(s * 1023) for s in xy)), (*PAPER, 255))
        for xy in ((0.50, 0.50), (0.24, 0.23), (0.84, 0.23)):
            with self.subTest(negative_space=xy):
                self.assertEqual(icon.getpixel(tuple(round(s * 1023) for s in xy)), (*COBALT, 255))
        # Only antialiasing contributes additional shades; no shading or gradients.
        solids = icon.getcolors(257)
        self.assertIsNotNone(solids)
        color_counts = {color: count for count, color in solids}
        self.assertGreater(color_counts[(*PAPER, 255)], 1024**2 * 0.20)
        self.assertGreater(color_counts[(*COBALT, 255)], 1024**2 * 0.65)

    def test_favicon_and_small_sizes_keep_both_pages_and_the_spine(self):
        for size in (16, 24, 32, 48):
            with self.subTest(size=size):
                icon = self.generator.generate_icon(size)
                self.assertFlatTile(icon)
                red = icon.getchannel("R")
                row = round(size * 0.45)
                self.assertGreater(red.getpixel((size // 4, row)), 235)
                self.assertGreater(red.getpixel((size - 1 - size // 4, row)), 235)
                for x in (size // 2 - 1, size // 2):
                    self.assertLess(red.getpixel((x, row)), 150)
                    self.assertGreater(red.getpixel((x, round(size * 0.67))), 235)
        self.assertEqual(
            (ROOT / "web/favicon.png").read_bytes(),
            (ROOT / "assets/branding/icon-16.png").read_bytes(),
        )

    def test_generators_reject_nonpositive_dimensions(self):
        for factory in (
            self.generator.generate_icon,
            self.generator.generate_maskable_icon,
            self.generator.generate_adaptive_foreground,
            self.generator.generate_monochrome_foreground,
        ):
            for size in (0, -1):
                with self.subTest(factory=factory.__name__, size=size):
                    with self.assertRaises(ValueError):
                        factory(size)

    def test_maskable_has_full_bleed_color_and_mark_inside_safe_circle(self):
        for size in (192, 512):
            with self.subTest(size=size):
                with Image.open(ROOT / f"web/icons/Icon-maskable-{size}.png") as icon:
                    self.assertFlatTile(icon)
                    points = _mark_points(icon)
                self.assertLessEqual(_radius(points, size), 0.40)
                # Catch accidentally double-scaled artwork or a blank tile.
                self.assertGreater(len(points), size**2 * 0.16)
                self.assertLess(min(x for x, _ in points), size * 0.23)
                self.assertGreater(max(x for x, _ in points), size * 0.77)

    def test_adaptive_and_themed_layers_share_a_transparent_safe_silhouette(self):
        directory = ROOT / ANDROID_RES / "drawable-nodpi"
        with Image.open(directory / "ic_launcher_foreground.png") as color, \
             Image.open(directory / "ic_launcher_monochrome.png") as themed:
            self.assertEqual(color.mode, "RGBA")
            self.assertEqual(themed.mode, "RGBA")
            alpha = color.getchannel("A")
            self.assertEqual(alpha.tobytes(), themed.getchannel("A").tobytes())
            self.assertEqual(alpha.getextrema(), (0, 255))
            self.assertEqual(alpha.getpixel((0, 0)), 0)
            points = _points_above(alpha, 8)
            self.assertLessEqual(_radius(points, alpha.width), 33 / 108)
            self.assertGreater(len(points), alpha.width**2 * 0.09)
            self.assertEqual(color.convert("RGB").getextrema(), tuple((v, v) for v in PAPER))
            self.assertEqual(themed.convert("RGB").getextrema(), tuple((v, v) for v in WHITE))

    def test_legacy_round_masks_do_not_clip_the_book(self):
        for density, size in ANDROID_SIZES.items():
            with self.subTest(density=density):
                relative = ROOT / ANDROID_RES / f"mipmap-{density}"
                with Image.open(relative / "ic_launcher.png") as icon:
                    self.assertFlatTile(icon)
                    ordinary = icon.convert("RGB")
                with Image.open(relative / "ic_launcher_round.png") as icon:
                    alpha = icon.getchannel("A")
                    self.assertEqual(alpha.getpixel((0, 0)), 0)
                    self.assertEqual(alpha.getpixel((size - 1, 0)), 0)
                    self.assertEqual(alpha.getpixel((size // 2, size // 2)), 255)
                    self.assertEqual(icon.convert("RGB").tobytes(), ordinary.tobytes())
                points = _mark_points(ordinary, threshold=50)
                self.assertLessEqual(_radius(points, size), 0.46)
                self.assertGreaterEqual(min(alpha.getpixel(point) for point in points), 250)

    def test_android_adaptive_resources_reference_the_correct_layers(self):
        res = ROOT / ANDROID_RES
        for version in (26, 33):
            for name in ("ic_launcher.xml", "ic_launcher_round.xml"):
                with self.subTest(version=version, name=name):
                    tree = ET.parse(res / f"mipmap-anydpi-v{version}" / name)
                    layers = {child.tag: child.attrib[ANDROID_NS + "drawable"] for child in tree.getroot()}
                    expected = {
                        "background": "@drawable/ic_launcher_background",
                        "foreground": "@drawable/ic_launcher_foreground",
                    }
                    if version == 33:
                        expected["monochrome"] = "@drawable/ic_launcher_monochrome"
                    self.assertEqual(layers, expected)
        gradient = ET.parse(res / "drawable/ic_launcher_background.xml").find("gradient")
        colors = ET.parse(res / "values/colors.xml")
        for attr in ("startColor", "endColor"):
            name = gradient.attrib[ANDROID_NS + attr].removeprefix("@color/")
            self.assertEqual(colors.find(f"color[@name='{name}']").text, "#1F53EE")

    def test_every_target_has_the_correct_dimensions_and_launchers_are_opaque(self):
        for path, size in _expected_png_sizes().items():
            with self.subTest(path=path):
                with Image.open(ROOT / path) as icon:
                    self.assertEqual(icon.size, size)
                    if IOS_APPICON in path.parents:
                        self.assertEqual(icon.mode, "RGB")
                        self.assertFlatTile(icon)
                    elif path.parts[0] in ("web", "assets"):
                        self.assertFlatTile(icon)
        self.assertEqual(
            (ROOT / "assets/branding/icon-master.png").read_bytes(),
            (ROOT / IOS_APPICON / "Icon-App-1024x1024@1x.png").read_bytes(),
        )
        with Image.open(ROOT / WINDOWS_ICON) as icon:
            self.assertEqual(icon.ico.sizes(), ICO_SIZES)
            for size in sorted(ICO_SIZES):
                with self.subTest(ico_frame=size):
                    frame = icon.ico.getimage(size).convert("RGBA")
                    self.assertEqual(frame.tobytes(), self.generator.generate_icon(size[0]).tobytes())

    def test_ios_catalog_drives_slot_generation_without_being_rewritten(self):
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory)
            _prepare_generation_root(target)
            metadata = target / IOS_APPICON / "Contents.json"
            catalog = json.loads(metadata.read_text(encoding="utf-8"))
            slot = "Icon-App-41x41@2x.png"
            catalog["images"].append({"filename": slot, "size": "41x41", "scale": "2x"})
            metadata.write_text(json.dumps(catalog), encoding="utf-8")
            before = metadata.read_bytes()

            paths = self.generator.write_all_assets(target)

            new_icon = target / IOS_APPICON / slot
            self.assertIn(new_icon, paths)
            self.assertEqual(metadata.read_bytes(), before)
            with Image.open(new_icon) as icon:
                self.assertEqual(icon.size, (82, 82))
                self.assertEqual(icon.mode, "RGB")
                self.assertFlatTile(icon)

    def test_invalid_ios_metadata_does_not_write_any_launcher_assets(self):
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory)
            _prepare_generation_root(target)
            existing = target / "assets/branding/icon-master.png"
            existing.parent.mkdir(parents=True)
            existing.write_bytes(b"existing launcher must survive invalid metadata")
            metadata_path = target / IOS_APPICON / "Contents.json"
            original = json.loads(metadata_path.read_text(encoding="utf-8"))
            for key, value in (
                ("size", "20x21"),
                ("filename", "../LaunchImage.imageset/LaunchImage.png"),
                ("filename", "..\\LaunchImage.imageset\\LaunchImage.png"),
                ("filename", "Contents.json"),
            ):
                with self.subTest(key=key, value=value):
                    metadata = json.loads(json.dumps(original))
                    metadata["images"][0][key] = value
                    metadata_path.write_text(json.dumps(metadata), encoding="utf-8")
                    before = _tree_hashes(target)
                    with self.assertRaises(ValueError):
                        self.generator.write_all_assets(target)
                    self.assertEqual(before, _tree_hashes(target))

    def test_generation_preserves_non_icon_resources_and_never_needs_archived_art(self):
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory)
            _prepare_generation_root(target)
            archive = target / ARCHIVED_ART / "app_icon_1024.png"
            archive.parent.mkdir(parents=True)
            archive.write_bytes(b"archive sentinel, not an input image")
            colors = target / ANDROID_RES / "values/colors.xml"
            colors.parent.mkdir(parents=True)
            colors.write_text(
                '<resources>\n'
                '    <!-- Keep the app theme and non-icon resources. -->\n'
                '    <color name="app_accent">#123456</color>\n'
                '    <item type="color" name="app_surface">@android:color/white</item>\n'
                '    <color name="ic_launcher_background_top">#000000</color>\n'
                '    <color name="ic_launcher_background_bottom">#000000</color>\n'
                '</resources>\n', encoding="utf-8",
            )
            sentinel = target / ANDROID_RES / "drawable/keep_me.xml"
            sentinel.parent.mkdir(parents=True)
            sentinel.write_bytes(b"unrelated Android resource")
            app_resources = [archive, sentinel, *(target / IOS_LAUNCH / name for name in LAUNCH_HASHES)]
            before = _file_hashes(app_resources, target)

            self.generator.write_all_assets(target)

            resources = ET.parse(colors)
            self.assertEqual(resources.find("color[@name='app_accent']").text, "#123456")
            self.assertEqual(resources.find("item[@name='app_surface']").text, "@android:color/white")
            self.assertIn("Keep the app theme", colors.read_text(encoding="utf-8"))
            for name in ("ic_launcher_background_top", "ic_launcher_background_bottom"):
                self.assertEqual(resources.find(f"color[@name='{name}']").text, "#1F53EE")
            self.assertEqual(before, _file_hashes(app_resources, target))

    def test_check_rejects_stale_nonrepresentative_asset_without_writing(self):
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory)
            _prepare_generation_root(target)
            self.generator.write_all_assets(target)
            stale = target / "assets/branding/icon-32.png"
            Image.new("RGBA", (32, 32), (*WHITE, 255)).save(stale)
            before = _tree_hashes(target)
            with self.assertRaisesRegex(SystemExit, "Missing or stale launcher asset:.*icon-32.png"):
                self.generator.check_assets(target)
            self.assertEqual(before, _tree_hashes(target))

    def test_check_accepts_crlf_xml_worktree_without_writing(self):
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory)
            _prepare_generation_root(target)
            self.generator.write_all_assets(target)
            colors = target / ANDROID_RES / "values/colors.xml"
            colors.write_bytes(colors.read_bytes().replace(b"\n", b"\r\n"))
            before = _tree_hashes(target)
            self.generator.check_assets(target)
            self.assertEqual(before, _tree_hashes(target))

    def test_launch_images_remain_byte_for_byte_unchanged(self):
        for filename, expected_hash in LAUNCH_HASHES.items():
            with self.subTest(filename=filename):
                self.assertEqual(
                    hashlib.sha256((ROOT / IOS_LAUNCH / filename).read_bytes()).hexdigest(),
                    expected_hash,
                )

    def test_two_full_generations_are_deterministic_and_match_repository(self):
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory)
            _prepare_generation_root(target)
            expected = _expected_generated_paths()
            self.assertEqual(len(expected), 42)
            paths = self.generator.write_all_assets(target)
            self.assertEqual(len(paths), len(expected))
            self.assertEqual({path.relative_to(target) for path in paths}, expected)
            first = _file_hashes(paths, target)
            self.assertEqual(paths, self.generator.write_all_assets(target))
            self.assertEqual(first, _file_hashes(paths, target))
            for relative in sorted(expected):
                with self.subTest(path=relative):
                    source, generated = ROOT / relative, target / relative
                    if relative.suffix == ".xml":
                        self.assertEqual(
                            source.read_text(encoding="utf-8"),
                            generated.read_text(encoding="utf-8"),
                        )
                    else:
                        self.assertEqual(source.read_bytes(), generated.read_bytes())


if __name__ == "__main__":
    unittest.main()

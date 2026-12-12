#!/usr/bin/env python3
"""Frame Folio's UI-test screenshots for the App Store.

Reads Folio/Screenshots/{iPhone,iPad}/NN-name.png and writes
Folio/fastlane/screenshots/en-US/{iPhone,iPad}-NN-name.png at the exact
sizes App Store Connect asks for: 1320x2868 (6.9-inch iPhone) and
2064x2752 (13-inch iPad). Only the screens listed in CAPTIONS are used,
in that order.

Usage: frame_screenshots.py <screenshots-dir> <output-dir>
Needs Pillow.
"""
import os
import sys

from PIL import Image, ImageDraw, ImageFilter, ImageFont

CAPTIONS = [
    ("brief", "Knows what it wants from you", "Deadlines, where to sign and what to fill, the moment you open it"),
    ("fill", "Fills any form for you", "Even a photo of a paper form. You check, Folio types."),
    ("ask", "Just say what to do", "“Sign page 3 and black out my account number”"),
    ("share", "Checks before you send", "Catches account numbers and hidden text, then shares a clean copy"),
    ("redact", "Redact for real", "Removed from the file for good, not just covered up"),
    ("mark", "Mark up with a finger or Pencil", "Pen, highlighter and eraser, with no clutter"),
    ("pages", "Reorder, rotate, merge", "Every page at a glance"),
    ("library", "Private by design", "No account. No servers. Everything stays on your phone."),
]

DEVICES = {
    "iPhone": {"size": (1320, 2868), "headline": 100, "subline": 50, "top": 170, "radius": 70, "side": 120, "bottom": 70},
    "iPad": {"size": (2064, 2752), "headline": 110, "subline": 54, "top": 150, "radius": 50, "side": 220, "bottom": 70},
}

TOP_COLOR = (79, 70, 229)
BOTTOM_COLOR = (124, 58, 237)

BOLD_FONTS = [
    "/System/Library/Fonts/SFNS.ttf",
    "/usr/share/fonts/opentype/inter/InterDisplay-Bold.otf",
    "/usr/share/fonts/opentype/inter/Inter-Bold.otf",
    "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
]
REGULAR_FONTS = [
    "/System/Library/Fonts/SFNS.ttf",
    "/usr/share/fonts/opentype/inter/InterDisplay-Medium.otf",
    "/usr/share/fonts/opentype/inter/Inter-Regular.otf",
    "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
]


def load_font(paths, size, weight):
    for path in paths:
        if not os.path.exists(path):
            continue
        font = ImageFont.truetype(path, size)
        try:
            font.set_variation_by_name(weight)
        except Exception:
            pass
        return font
    return ImageFont.load_default(size=size)


def gradient(size):
    width, height = size
    column = Image.new("RGB", (1, height))
    for y in range(height):
        t = y / max(1, height - 1)
        column.putpixel((0, y), tuple(int(a + (b - a) * t) for a, b in zip(TOP_COLOR, BOTTOM_COLOR)))
    return column.resize(size)


def wrap(draw, text, font, max_width):
    words = text.split()
    lines, current = [], ""
    for word in words:
        candidate = f"{current} {word}".strip()
        if draw.textlength(candidate, font=font) <= max_width or not current:
            current = candidate
        else:
            lines.append(current)
            current = word
    if current:
        lines.append(current)
    return lines


def rounded(image, radius):
    mask = Image.new("L", image.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, image.size[0] - 1, image.size[1] - 1], radius=radius, fill=255)
    out = Image.new("RGBA", image.size)
    out.paste(image, (0, 0), mask)
    return out, mask


def frame(source_path, output_path, device, headline, subline):
    spec = DEVICES[device]
    width, height = spec["size"]
    canvas = gradient(spec["size"]).convert("RGBA")
    draw = ImageDraw.Draw(canvas)

    head_font = load_font(BOLD_FONTS, spec["headline"], "Bold")
    sub_font = load_font(REGULAR_FONTS, spec["subline"], "Medium")
    max_text = width - 2 * spec["side"] + 80

    y = spec["top"]
    for line in wrap(draw, headline, head_font, max_text):
        line_width = draw.textlength(line, font=head_font)
        draw.text(((width - line_width) / 2, y), line, font=head_font, fill=(255, 255, 255, 255))
        y += int(spec["headline"] * 1.12)
    y += int(spec["subline"] * 0.45)
    for line in wrap(draw, subline, sub_font, max_text):
        line_width = draw.textlength(line, font=sub_font)
        draw.text(((width - line_width) / 2, y), line, font=sub_font, fill=(255, 255, 255, 222))
        y += int(spec["subline"] * 1.3)
    y += int(spec["subline"] * 0.9)

    shot = Image.open(source_path).convert("RGB")
    available_height = height - y - spec["bottom"]
    available_width = width - 2 * spec["side"]
    scale = min(available_width / shot.width, available_height / shot.height)
    shot = shot.resize((int(shot.width * scale), int(shot.height * scale)), Image.LANCZOS)
    radius = int(spec["radius"] * scale / 0.75)
    shot, mask = rounded(shot, radius)
    x = (width - shot.width) // 2

    shadow = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    shadow_mask = Image.new("L", canvas.size, 0)
    shadow_mask.paste(mask, (x, y + 28))
    shadow.putalpha(shadow_mask.point(lambda value: int(value * 0.38)))
    shadow = shadow.filter(ImageFilter.GaussianBlur(36))
    canvas = Image.alpha_composite(canvas, shadow)

    rim = Image.new("RGBA", (shot.width + 16, shot.height + 16), (0, 0, 0, 0))
    ImageDraw.Draw(rim).rounded_rectangle([0, 0, rim.width - 1, rim.height - 1], radius=radius + 8, fill=(20, 18, 40, 255))
    canvas.alpha_composite(rim, (x - 8, y - 8))
    canvas.alpha_composite(shot, (x, y))

    canvas.convert("RGB").save(output_path, "PNG", optimize=True)


def main(source_dir, output_dir):
    os.makedirs(output_dir, exist_ok=True)
    for name in os.listdir(output_dir):
        if name.endswith(".png"):
            os.remove(os.path.join(output_dir, name))
    written = 0
    for device in DEVICES:
        folder = os.path.join(source_dir, device)
        if not os.path.isdir(folder):
            continue
        files = {f.split("-", 1)[1].rsplit(".", 1)[0]: f for f in os.listdir(folder) if f.endswith(".png") and "-" in f}
        for index, (key, headline, subline) in enumerate(CAPTIONS, start=1):
            if key not in files:
                print(f"skip {device} {key}: no screenshot")
                continue
            output = os.path.join(output_dir, f"{device}-{index:02d}-{key}.png")
            frame(os.path.join(folder, files[key]), output, device, headline, subline)
            written += 1
            print("wrote", output)
    print(f"{written} framed screenshots")
    return 0 if written else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], sys.argv[2]))

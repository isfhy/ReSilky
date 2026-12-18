#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""
Generate Apple HIG compliant ReSilky app icon assets from a source artwork PNG.
Produces:
  - <out-dir>/AppIcon-1024.png  (1024x1024 RGBA sRGB master with 824x824 n=4.6 squircle & soft shadow)
  - <out-dir>/AppIcon.icns      (compressed target ~230 KB, hard budget <= 500,000 B macOS multi-resolution .icns verified with iconutil)
"""

import argparse
import io
import math
import os
import shutil
import struct
import subprocess
import sys
from typing import Dict, List, Tuple

from PIL import Image, ImageDraw, ImageFilter, ImageEnhance


# Apple ICNS OSType chunks covering all standard macOS sizes (16..1024)
# Note: icp4/icp5/ic11/ic12/ic07/ic13/ic08/ic14/ic09/ic10 are PNG-capable chunks on macOS 10.7+.
ICNS_CHUNKS: List[Tuple[bytes, int, str]] = [
    (b"icp4", 16, "16x16"),
    (b"icp5", 32, "32x32"),
    (b"ic11", 32, "16x16@2x"),
    (b"ic12", 64, "32x32@2x"),
    (b"ic07", 128, "128x128"),
    (b"ic13", 256, "128x128@2x"),
    (b"ic08", 256, "256x256"),
    (b"ic14", 512, "256x256@2x"),
    (b"ic09", 512, "512x512"),
    (b"ic10", 1024, "512x512@2x"),
]

ICONSET_FILES: List[Tuple[str, int]] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]


def make_superellipse_mask(size: int, box_size: float, exponent: float, ss: int = 4) -> Image.Image:
    """Create a super-sampled anti-aliased superellipse mask centered on a size x size canvas."""
    hi = size * ss
    half_box = (box_size * ss) / 2.0
    center = (hi - 1) / 2.0

    # Precompute 1D normalized coordinates in [-1, 1] relative to half_box
    xs = [abs((x - center) / half_box) for x in range(hi)]
    ys = [abs((y - center) / half_box) for y in range(hi)]
    x_pow = [v ** exponent for v in xs]
    y_pow = [v ** exponent for v in ys]

    buf = bytearray(hi * hi)
    idx = 0
    for yp in y_pow:
        if yp > 1.02:
            idx += hi
            continue
        for xp in x_pow:
            if xp + yp <= 1.0:
                buf[idx] = 255
            idx += 1

    hi_mask = Image.frombytes("L", (hi, hi), bytes(buf))
    return hi_mask.resize((size, size), Image.Resampling.LANCZOS)


def make_feathered_superellipse_mask(
    size: int,
    half_box: float,
    exponent: float,
    r_inner: float,
    r_outer: float,
) -> Image.Image:
    """Smooth feathered mask: 255 for r_norm <= r_inner, 0 for r_norm >= r_outer."""
    center = (size - 1) / 2.0
    xs = [abs((x - center) / half_box) for x in range(size)]
    ys = [abs((y - center) / half_box) for y in range(size)]
    x_pow = [v ** exponent for v in xs]
    y_pow = [v ** exponent for v in ys]
    inv_exp = 1.0 / exponent
    span = r_outer - r_inner

    buf = bytearray(size * size)
    idx = 0
    for yp in y_pow:
        if yp >= (r_outer ** exponent):
            idx += size
            continue
        for xp in x_pow:
            s = xp + yp
            if s <= (r_inner ** exponent):
                buf[idx] = 255
            elif s < (r_outer ** exponent):
                r = s ** inv_exp
                t = (r_outer - r) / span
                # Smoothstep
                t = t * t * (3.0 - 2.0 * t)
                buf[idx] = max(0, min(255, int(round(t * 255.0))))
            idx += 1
    return Image.frombytes("L", (size, size), bytes(buf))


def make_graphite_base(size: int) -> Image.Image:
    """Create matte space-graphite gradient matching the interior of the refined GPT artwork."""
    # Sampled corners from source interior:
    # TL=(39,47,57), TR=(28,36,46), BL=(23,30,38), BR=(22,28,36)
    tl = (39.0, 47.0, 57.0)
    tr = (28.0, 36.0, 46.0)
    bl = (23.0, 30.0, 38.0)
    br = (22.0, 28.0, 36.0)

    buf = bytearray(size * size * 3)
    inv = 1.0 / max(1, size - 1)
    idx = 0
    for y in range(size):
        vy = y * inv
        left = (
            tl[0] + (bl[0] - tl[0]) * vy,
            tl[1] + (bl[1] - tl[1]) * vy,
            tl[2] + (bl[2] - tl[2]) * vy,
        )
        right = (
            tr[0] + (br[0] - tr[0]) * vy,
            tr[1] + (br[1] - tr[1]) * vy,
            tr[2] + (br[2] - tr[2]) * vy,
        )
        for x in range(size):
            ux = x * inv
            buf[idx] = int(round(left[0] + (right[0] - left[0]) * ux))
            buf[idx + 1] = int(round(left[1] + (right[1] - left[1]) * ux))
            buf[idx + 2] = int(round(left[2] + (right[2] - left[2]) * ux))
            idx += 3

    return Image.frombytes("RGB", (size, size), bytes(buf)).convert("RGBA")


def detect_subject_center_and_span(im: Image.Image) -> Tuple[float, float, float]:
    """Detect non-white squircle center & inner crop span from source RGB image."""
    gray = im.convert("L")
    mask = gray.point(lambda v: 255 if v < 120 else 0)
    bbox = mask.getbbox()
    if not bbox:
        raise RuntimeError("Could not detect icon squircle foreground in source image")
    x0, y0, x1, y1 = bbox
    cx = (x0 + x1) / 2.0
    cy = (y0 + y1) / 2.0
    bw = x1 - x0
    bh = y1 - y0
    # Use slight inset span inside the outer border so edges blend cleanly
    span = min(bw, bh)
    return cx, cy, span


def compose_master_1024(source_path: str) -> Image.Image:
    """Build 1024x1024 Apple HIG compliant RGBA master icon."""
    src = Image.open(source_path).convert("RGB")
    cx, cy, span = detect_subject_center_and_span(src)

    # Crop square centered on the detected squircle
    crop_half = span / 2.0
    crop_box = (
        int(round(cx - crop_half)),
        int(round(cy - crop_half)),
        int(round(cx + crop_half)),
        int(round(cy + crop_half)),
    )
    cropped = src.crop(crop_box)

    canvas_size = 1024
    squircle_size = 824  # Apple HIG standard 824x824 inside 1024x1024
    offset = (canvas_size - squircle_size) // 2  # 100

    # Resize cropped square to 824x824 and feather out source n~3.72 corner & white border
    # Keeping r_norm <= 0.895 preserves 100% of wave pixels while fading out well before source corners (r_norm ~ 1.0)
    cropped_824 = cropped.resize((squircle_size, squircle_size), Image.Resampling.LANCZOS).convert("RGBA")
    feather = make_feathered_superellipse_mask(
        size=squircle_size,
        half_box=squircle_size / 2.0,
        exponent=3.72,
        r_inner=0.885,
        r_outer=0.950,
    )

    base_824 = make_graphite_base(squircle_size)
    composited_824 = Image.composite(cropped_824, base_824, feather)

    # Place onto 1024x1024 canvas and clip with 4x supersampled Apple HIG n=4.6 squircle
    card_layer = Image.new("RGBA", (canvas_size, canvas_size), (0, 0, 0, 0))
    card_layer.paste(composited_824, (offset, offset))

    # Draw subtle inner highlight rim & crisp dark outer rim at 4x supersampling before clipping
    ss = 4
    hi_size = canvas_size * ss
    rim_overlay = Image.new("RGBA", (hi_size, hi_size), (0, 0, 0, 0))
    draw = ImageDraw.Draw(rim_overlay)

    # Create mask ring using difference of superellipse masks at 4x? Easier: compute crisp ring directly on 1024 using masks
    outer_mask_1024 = make_superellipse_mask(canvas_size, float(squircle_size), exponent=4.6, ss=4)
    inner_mask_1024 = make_superellipse_mask(canvas_size, float(squircle_size - 3), exponent=4.6, ss=4)
    inner2_mask_1024 = make_superellipse_mask(canvas_size, float(squircle_size - 6), exponent=4.6, ss=4)

    # Outer dark crisp hairline (1.5px)
    from PIL import ImageChops
    outer_ring_alpha = ImageChops.subtract(outer_mask_1024, inner_mask_1024)
    dark_rim = Image.new("RGBA", (canvas_size, canvas_size), (8, 12, 18, 0))
    dark_rim.putalpha(outer_ring_alpha.point(lambda a: int(round(a * 0.72))))

    # Inner subtle vertical gradient silver rim (1.5px inside)
    inner_ring_alpha = ImageChops.subtract(inner_mask_1024, inner2_mask_1024)
    inner_rim = Image.new("RGBA", (canvas_size, canvas_size), (0, 0, 0, 0))
    rim_px = inner_rim.load()
    ring_px = inner_ring_alpha.load()
    for y in range(canvas_size):
        t = max(0.0, min(1.0, (y - offset) / float(squircle_size)))
        r = int(round(195 - 55 * t))
        g = int(round(214 - 52 * t))
        b = int(round(234 - 50 * t))
        strength = 0.25 - 0.13 * t
        for x in range(canvas_size):
            a = ring_px[x, y]
            if a > 0:
                rim_px[x, y] = (r, g, b, int(round(a * strength)))

    # Clip card_layer strictly to Apple n=4.6 squircle
    card_layer.putalpha(outer_mask_1024)
    card_layer = Image.alpha_composite(card_layer, inner_rim)
    card_layer = Image.alpha_composite(card_layer, dark_rim)

    # Apple HIG soft downward ambient shadow (centered, offsetY=+12, blur=15, alpha=0.26)
    shadow_alpha = outer_mask_1024.point(lambda a: int(round(a * 0.26)))
    shadow_layer = Image.new("RGBA", (canvas_size, canvas_size), (0, 0, 0, 0))
    shadow_shifted = Image.new("L", (canvas_size, canvas_size), 0)
    shadow_shifted.paste(shadow_alpha, (0, 12))
    shadow_blurred = shadow_shifted.filter(ImageFilter.GaussianBlur(radius=15))
    shadow_blurred = shadow_blurred.point(lambda a: 0 if a <= 2 else a)
    shadow_layer.putalpha(shadow_blurred)

    final = Image.alpha_composite(shadow_layer, card_layer)
    # Free unused dummy objects
    _ = draw
    _ = rim_overlay
    return final


def clean_near_zero_alpha(im: Image.Image, threshold: int = 2) -> Image.Image:
    """Zero out near-transparent fringe pixels so palette quantization cannot form faint box halos."""
    out = im.copy()
    px = out.load()
    w, h = out.size
    for y in range(h):
        for x in range(w):
            if px[x, y][3] <= threshold:
                px[x, y] = (0, 0, 0, 0)
    return out


def resize_for_icns(master: Image.Image, target_size: int) -> Image.Image:
    """Resize master 1024x1024 icon to target size with gentle small-size clarity enhancement."""
    if target_size == master.width:
        out = master.copy()
    else:
        out = master.resize((target_size, target_size), Image.Resampling.LANCZOS)
    if target_size <= 32:
        # Mild unsharp & saturation boost so 16px/32px strokes stay crisp in menu/Finder lists
        rgb = out.convert("RGB")
        alpha = out.getchannel("A")
        rgb = ImageEnhance.Sharpness(rgb).enhance(1.22)
        rgb = ImageEnhance.Color(rgb).enhance(1.06)
        out = rgb.convert("RGBA")
        out.putalpha(alpha)
    return clean_near_zero_alpha(out, threshold=2)


def encode_png(im: Image.Image, quantize_colors: int = 0) -> bytes:
    """Encode PIL RGBA image to optimized PNG bytes; optionally quantize using FASTOCTREE."""
    buf = io.BytesIO()
    if quantize_colors > 0:
        q = im.quantize(colors=quantize_colors, method=Image.Quantize.FASTOCTREE, dither=Image.Dither.FLOYDSTEINBERG)
        # Ensure all near-zero transparent fringe entries in palette have exact alpha=0
        pal = q.getpalette("RGBA")
        if pal:
            rgb_pal: List[int] = []
            trns = bytearray()
            for i in range(len(pal) // 4):
                r, g, b, a = pal[i * 4 : i * 4 + 4]
                if r + g + b <= 18 and a <= 6:
                    a = 0
                rgb_pal.extend([r, g, b])
                trns.append(a)
            q.putpalette(rgb_pal, rawmode="RGB")
            q.info["transparency"] = bytes(trns)
        q.save(buf, format="PNG", optimize=True, compress_level=9)
    else:
        im.save(buf, format="PNG", optimize=True, compress_level=9)
    return buf.getvalue()


def extract_iconutil_chunks(iconset_dir: str, tmp_dir: str) -> Dict[bytes, bytes]:
    """Run iconutil -c icns to obtain native macOS ic04/ic05/info and baseline PNG chunks."""
    baseline_icns = os.path.join(tmp_dir, "baseline.icns")
    subprocess.run(["iconutil", "-c", "icns", iconset_dir, "-o", baseline_icns], check=True)
    data = open(baseline_icns, "rb").read()
    chunks: Dict[bytes, bytes] = {}
    pos = 8
    while pos < len(data):
        tag, length = struct.unpack(">4sI", data[pos:pos + 8])
        chunks[tag] = data[pos + 8:pos + length]
        pos += length
    return chunks


def pack_icns_from_chunks(ordered_chunks: List[Tuple[bytes, bytes]]) -> bytes:
    """Pack ordered (OSType, payload) chunks into an Apple ICNS container."""
    parts = [struct.pack(">4sI", tag, 8 + len(payload)) + payload for tag, payload in ordered_chunks]
    body = b"".join(parts)
    return struct.pack(">4sI", b"icns", 8 + len(body)) + body


def verify_icns_with_system(icns_path: str, tmp_dir: str) -> None:
    """Verify .icns using iconutil round-trip unpack + sips + AppKit NSImage."""
    unpack_dir = os.path.join(tmp_dir, "unpacked.iconset")
    if os.path.exists(unpack_dir):
        shutil.rmtree(unpack_dir)
    subprocess.run(["iconutil", "-c", "iconset", icns_path, "-o", unpack_dir], check=True)
    subprocess.run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", icns_path], check=True, stdout=subprocess.DEVNULL)

    swift_check = """
import AppKit
import Foundation
let path = CommandLine.arguments[1]
guard let img = NSImage(contentsOfFile: path), img.isValid, !img.representations.isEmpty else {
    fputs("NSImage failed to load icns\\n", stderr)
    exit(1)
}
print("NSImage reps:", img.representations.count)
"""
    subprocess.run(["swift", "-", icns_path], input=swift_check, text=True, check=True)


def main() -> int:
    parser = argparse.ArgumentParser(description="Build Apple HIG AppIcon-1024.png and slim AppIcon.icns")
    parser.add_argument("source_png", help="Path to source high-resolution icon PNG")
    parser.add_argument("--out-dir", default="assets", help="Output directory (default: assets)")
    parser.add_argument("--max-icns-bytes", type=int, default=240000, help="Target max AppIcon.icns size (default: 240000)")
    args = parser.parse_args()

    os.makedirs(args.out_dir, exist_ok=True)
    master = compose_master_1024(args.source_png)

    master_path = os.path.join(args.out_dir, "AppIcon-1024.png")
    master.save(master_path, format="PNG", optimize=True)
    print(f"Wrote {master_path} ({os.path.getsize(master_path):,} B)")

    # Render all unique sizes once
    unique_sizes = sorted({s for _, s, _ in ICNS_CHUNKS})
    resized: Dict[int, Image.Image] = {s: resize_for_icns(master, s) for s in unique_sizes}

    tmp_dir = os.path.join(os.path.dirname(os.path.abspath(args.out_dir)), ".resilky_build_tmp", "icon_gen")
    os.makedirs(tmp_dir, exist_ok=True)
    iconset_dir = os.path.join(tmp_dir, "AppIcon.iconset")
    os.makedirs(iconset_dir, exist_ok=True)
    try:
        for fname, sz in ICONSET_FILES:
            resized[sz].save(os.path.join(iconset_dir, fname), format="PNG", optimize=True)

        # Let Apple iconutil produce genuine native ic04/ic05 ARGB + ic11/ic12/ic07 + info chunks
        native_chunks = extract_iconutil_chunks(iconset_dir, tmp_dir)

        png_256 = encode_png(resized[256], quantize_colors=0)
        png_512 = encode_png(resized[512], quantize_colors=256)
        png_1024 = encode_png(resized[1024], quantize_colors=256)

        ordered: List[Tuple[bytes, bytes]] = [
            (b"ic04", native_chunks[b"ic04"]),
            (b"ic05", native_chunks[b"ic05"]),
            (b"ic11", native_chunks[b"ic11"]),
            (b"ic12", native_chunks[b"ic12"]),
            (b"ic07", native_chunks[b"ic07"]),
            (b"ic13", png_256),
            (b"ic08", png_256),
            (b"ic14", png_512),
            (b"ic09", png_512),
            (b"ic10", png_1024),
        ]
        if b"info" in native_chunks:
            ordered.append((b"info", native_chunks[b"info"]))

        icns_bytes = pack_icns_from_chunks(ordered)
        icns_path = os.path.join(args.out_dir, "AppIcon.icns")
        with open(icns_path, "wb") as f:
            f.write(icns_bytes)

        icns_sz = os.path.getsize(icns_path)
        print(f"Wrote {icns_path} ({icns_sz:,} B, mode=native-16..256-RGBA + 512/1024-PAL256, budget={args.max_icns_bytes:,} B)")
        if icns_sz > 500000:
            raise RuntimeError(f"AppIcon.icns exceeds hard 500,000 B limit: {icns_sz}")

        verify_icns_with_system(icns_path, tmp_dir)
        print("Verified AppIcon.icns with iconutil, sips, and NSImage OK")
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)

    return 0


if __name__ == "__main__":
    sys.exit(main())

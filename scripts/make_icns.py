#!/usr/bin/env python3
"""Pack PNG renders of the app icon into an .icns file (works on any OS, no iconutil needed).

Usage: scripts/make_icns.py PNG_DIR OUTPUT.icns

PNG_DIR must contain icon_16.png, icon_32.png, icon_64.png, icon_128.png, icon_256.png,
icon_512.png and icon_1024.png, square renders of Resources/AppIcon/AppIcon.svg. For example:
    for s in 16 32 64 128 256 512 1024; do
        rsvg-convert -w $s -h $s Resources/AppIcon/AppIcon.svg -o build/icon/icon_$s.png
    done
"""

import struct
import sys
from pathlib import Path

# icns element type -> pixel size of the PNG it holds
ELEMENTS = [
    ("icp4", 16),
    ("icp5", 32),
    ("ic11", 32),  # 16, 32, 16@2x
    ("ic12", 64),
    ("ic07", 128),
    ("ic13", 256),  # 32@2x, 128, 128@2x
    ("ic08", 256),
    ("ic14", 512),
    ("ic09", 512),  # 256, 256@2x, 512
    ("ic10", 1024),  # 512@2x
]


def main() -> None:
    """Read the PNGs named on the command line and write the .icns file."""
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    png_dir, output = Path(sys.argv[1]), Path(sys.argv[2])
    body = b""
    for kind, size in ELEMENTS:
        data = (png_dir / f"icon_{size}.png").read_bytes()
        if data[:8] != b"\x89PNG\r\n\x1a\n":
            sys.exit(f"icon_{size}.png is not a PNG")
        width, height = struct.unpack(">II", data[16:24])
        if (width, height) != (size, size):
            sys.exit(f"icon_{size}.png is {width}x{height}, expected {size}x{size}")
        body += kind.encode("ascii") + struct.pack(">I", len(data) + 8) + data
    output.write_bytes(b"icns" + struct.pack(">I", len(body) + 8) + body)
    print(f"Wrote {output} ({len(body) + 8} bytes)")


if __name__ == "__main__":
    main()

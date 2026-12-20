#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Place the app to the left of Applications without launching or scripting Finder."""
import plistlib
import struct
import sys
from pathlib import Path


def words(*values):
    return struct.pack(f">{len(values)}I", *values)


def record(name, code, payload):
    key = name.encode("utf-16be")
    return words(len(key) // 2) + key + code + payload


def blob(name, code, value):
    return record(name, code + b"blob", words(len(value)) + value)


def plist(value):
    return plistlib.dumps(value, fmt=plistlib.FMT_BINARY)


def layout(app):
    # One leaf is enough for the view preferences and the two icon locations.
    window = dict(ShowToolbar=False, ShowSidebar=False, ShowStatusBar=False,
                  ShowPathbar=False, WindowBounds="{{140, 150}, {540, 248}}")
    icons = dict(viewOptionsVersion=1, arrangeBy="none", iconSize=104.0, textSize=13.0,
                 labelOnBottom=True, gridSpacing=100.0, showItemInfo=False,
                 showIconPreview=True, backgroundType=0, scrollPositionX=0.0, scrollPositionY=0.0)
    rows = [
        blob(".", b"bwsp", plist(window)),
        blob(".", b"icvp", plist(icons)),
        record(".", b"vSrnlong", words(1)),
        record(".", b"vstltype", b"icnv"),
        blob("Applications", b"Iloc", words(405, 103, 0xffffffff, 0xffff0000)),
        blob(app, b"Iloc", words(135, 103, 0xffffffff, 0xffff0000)),
    ]
    leaf = words(0, len(rows)) + b"".join(rows)
    if len(leaf) > 2048:
        raise ValueError("DMG layout exceeds one Finder metadata page")

    # Bud1 offsets start after the version word. The three allocated blocks
    # are the allocator table (6144), DSDB header (64) and leaf (4096).
    table = words(3, 0, 6144 | 11, 64 | 5, 4096 | 11) + bytes(253 * 4)
    table += words(1) + b"\x04DSDB" + words(1)
    for power in range(32):
        free = [32, 96] if power == 5 else [1 << power] if 7 <= power <= 11 or 13 <= power <= 30 else []
        table += words(len(free), *free)
    header = b"Bud1" + words(6144, 2048, 6144, 4096 | 11)
    tree = words(2, 0, len(rows), 1, 4096)
    return words(1) + header.ljust(64, b"\0") + tree.ljust(4032, b"\0") + leaf.ljust(2048, b"\0") + table.ljust(2048, b"\0")


if __name__ == "__main__":
    stage = Path(sys.argv[1])
    app, = stage.glob("BlackWine*.app")
    if not app.is_dir() or (stage / "Applications").readlink() != Path("/Applications"):
        raise ValueError("Expected one staged BlackWine app and an Applications link")
    with (stage / ".DS_Store").open("xb") as output:
        output.write(layout(app.name))

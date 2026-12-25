#!/usr/bin/env python3
"""Check that a TrueType font's cmap covers the given code points (stdlib only).

Usage: font-has-glyphs.py <font.ttf> <U+F179 | char>...   Exit 1 and list the missing ones.
"""
import struct
import sys


def cmap_codepoints(path):
    data = open(path, "rb").read()
    num_tables = struct.unpack(">H", data[4:6])[0]
    cmap_off = None
    for i in range(num_tables):
        tag, _, off, _ = struct.unpack(">4sIII", data[12 + 16 * i : 28 + 16 * i])
        if tag == b"cmap":
            cmap_off = off
    if cmap_off is None:
        raise ValueError("no cmap table")
    n = struct.unpack(">H", data[cmap_off + 2 : cmap_off + 4])[0]
    points = set()
    for i in range(n):
        off = struct.unpack(">I", data[cmap_off + 4 + 8 * i + 4 : cmap_off + 4 + 8 * i + 8])[0]
        base = cmap_off + off
        fmt = struct.unpack(">H", data[base : base + 2])[0]
        if fmt == 4:
            segx2 = struct.unpack(">H", data[base + 6 : base + 8])[0]
            seg = segx2 // 2
            ends = struct.unpack(f">{seg}H", data[base + 14 : base + 14 + segx2])
            starts = struct.unpack(f">{seg}H", data[base + 16 + segx2 : base + 16 + 2 * segx2])
            for s, e in zip(starts, ends):
                if s != 0xFFFF:
                    points.update(range(s, e + 1))
        elif fmt == 12:
            groups = struct.unpack(">I", data[base + 12 : base + 16])[0]
            for g in range(groups):
                s, e, _ = struct.unpack(">III", data[base + 16 + 12 * g : base + 28 + 12 * g])
                points.update(range(s, e + 1))
    return points


def parse(arg):
    return int(arg[2:], 16) if arg.upper().startswith("U+") else ord(arg)


def main(argv):
    if len(argv) < 3:
        print(__doc__)
        return 2
    have = cmap_codepoints(argv[1])
    missing = [a for a in argv[2:] if parse(a) not in have]
    for a in missing:
        print(f"missing: {a} (U+{parse(a):04X})")
    return 1 if missing else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

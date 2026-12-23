#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Teletext snapshots for the tests (tests/pages.bats), written from the guest's docs/snapshot.md
# and docs/edition.md with struct and zlib, independently of the show's reader (src/pages.c), which
# the tests check against it. Everything in them is made up.
#   mkpages.py <out> [spec.json|-]          a snapshot from a spec
#   mkpages.py <out> --kind <kind>          a valid one of a kind: full, pause, ads-off, max
#   mkpages.py <out> --break <rule>         the full one with one rule of the format broken
#   mkpages.py breaks                       the rules --break knows
# The spec is JSON, every key optional:
#   {"written_at": 1800000000, "state": 1, "code": "000000",
#    "pages": [{"number": 100, "sub": 1, "dwell": 15, "rows": {"5": ["text", 13, "more"]}}]}
# A row is a list of texts (in the German national set) and control codes (numbers), from column 0.
# The writer moves files into place with rename, as the guest does.
import json
import os
import struct
import sys
import zlib

SIZE = 185924
ENTRY = 968
WRITTEN = 1800000000
NATIONAL = dict(zip("§ÄÖÜ°äöüß■", (0x40, 0x5B, 0x5C, 0x5D, 0x60, 0x7B, 0x7C, 0x7D, 0x7E, 0x7F)))


def cells(tokens):
    out = bytearray()
    for t in tokens:
        if isinstance(t, int):
            out.append(t)
        else:
            out += bytes(NATIONAL.get(c, ord(c)) for c in t)
    assert len(out) <= 40, tokens
    return bytes(out).ljust(40, b" ")


def entry(page):
    grid = bytearray(b" " * 960)
    for row, tokens in page.get("rows", {}).items():
        grid[int(row) * 40:int(row) * 40 + 40] = cells(tokens)
    return struct.pack("<HBB4x", page["number"], page.get("sub", 1), page.get("dwell", 10)) + bytes(grid)


def build(written_at=WRITTEN, state=1, code="000000", pages=()):
    head = struct.pack("<8sIIqBB6sH30x", b"RPOSTSHW", 1, SIZE, written_at, state, 0, code.encode("ascii"), len(pages))
    body = b"".join(entry(p) for p in pages)
    return seal(bytearray((head + body).ljust(SIZE - 4, b"\0") + bytes(4)))


def seal(data):
    data[SIZE - 4:] = struct.pack("<I", zlib.crc32(bytes(data[:SIZE - 4])))
    return data


def title(number, sub=1, dwell=10):
    return {"number": number, "sub": sub, "dwell": dwell,
            "rows": {"1": [13, 3, f"SEITE {number}/{sub}"], "4": [f"erfundener Text {number}"]}}


FIXED = [100, 101, 200, 777]
COMPOSED = [300, 301, 302, 303, 304, 305, 351, 352, 353, 354, 355]


def full():
    pages = [title(n) for n in FIXED + COMPOSED] + [title(899, 1), title(899, 2)]
    return dict(pages=sorted(pages, key=lambda p: (p["number"], p["sub"])))


def maximum():
    numbers = [(100 + i, 1) for i in range(100)] + [(300 + i, 1) for i in range(64)] + [(850, s) for s in range(1, 29)]
    return dict(pages=[title(n, s) for n, s in sorted(numbers)])


KINDS = {
    "full": full,
    "pause": lambda: dict(state=2, code="\0" * 6),
    "ads-off": lambda: dict(state=3, code="\0" * 6, pages=[title(n) for n in FIXED]),
    "max": maximum,
}

# One violation each; the rest of the file stays as the format wants it. The entries of full() are
# 100, 101, 200, 300..355, 777, 899/1, 899/2; the breaks of a page go into the last one, which is
# not the first on screen.
LAST = 64 + ENTRY * 16


def put(at, value):
    def go(d):
        d[at:at + len(value)] = value
        return d
    return go


def header(**kw):
    def go(_):
        return build(**{**full(), **kw})
    return go


def paged(pages, **kw):
    def go(_):
        return build(pages=pages, **kw)
    return go


def grid(row, col, value, at=LAST):
    return put(at + 8 + 40 * row + col, bytes([value]))


def checksum(d):
    d[LAST + 8 + 200] ^= 1
    return d


many = [title(n) for n in list(range(100, 227))]  # 127 fixed pages
BREAKS = {
    "truncated": lambda d: d[:-1],
    "one-byte-more": lambda d: d + b"\0",
    "checksum": checksum,
    "magic": put(0, b"r"),
    "version": put(8, struct.pack("<I", 2)),
    "size-field": put(12, struct.pack("<I", SIZE + 1)),
    "written-zero": header(written_at=0),
    "written-negative": header(written_at=-1),
    "written-huge": header(written_at=253402300800),
    "state-0": put(24, b"\0"),
    "state-4": put(24, b"\4"),
    "reserved-25": put(25, b"\1"),
    "reserved-63": put(63, b"\1"),
    "code-letter": header(code="0000U0"),
    "code-letter-i": header(code="0000I0"),
    "code-letter-l": header(code="0000L0"),
    "code-letter-o": header(code="0000O0"),
    "code-lower": header(code="00000a"),
    "code-short": header(code="00000\0"),
    "code-first-nul": header(code="\x0000000"),
    "code-ads-off": paged([title(n) for n in FIXED], state=3),
    "code-pause": paged([], state=2),
    "count-193": put(32, struct.pack("<H", 193)),
    "pause-with-page": paged([title(100)], state=2, code="\0" * 6),
    "ads-off-with-ads": header(state=3, code="\0" * 6),
    "page-99": put(64, struct.pack("<H", 99)),
    "page-900": put(LAST, struct.pack("<H", 900)),
    "page-order": put(LAST, struct.pack("<H", 100)),
    "page-twice": put(LAST + 2, b"\1"),
    "subpage-0": put(LAST + 2, b"\0"),
    "subpage-100": put(LAST + 2, bytes([100])),
    "dwell-4": put(LAST + 3, bytes([4])),
    "dwell-121": put(LAST + 3, bytes([121])),
    "page-reserved": put(LAST + 4, b"\1"),
    "page-reserved-7": put(LAST + 7, b"\1"),
    "byte-00": grid(5, 0, 0x00),
    "byte-esc": grid(5, 0, 0x1B),
    "byte-80": grid(23, 39, 0x80),
    "header-row": grid(0, 39, ord("x")),
    "double-height-last-row": grid(23, 39, 0x0D),
    "unused-entry": put(64 + ENTRY * 17, b"\1"),
    "unused-last-byte": put(SIZE - 5, b"\1"),
    "composed-65": paged(many + [title(n) for n in range(300, 365)]),
    "fixed-129": paged([title(n) for n in range(100, 229)] + [title(n) for n in range(300, 363)]),
}


def write(path, data):
    with open(path + ".tmp", "wb") as f:
        f.write(data)
    os.replace(path + ".tmp", path)


def main(args):
    if args == ["breaks"]:
        print("\n".join(BREAKS))
        return
    out, rest = args[0], args[1:]
    if rest[:1] == ["--kind"]:
        data = build(**KINDS[rest[1]]())
    elif rest[:1] == ["--break"]:
        data = BREAKS[rest[1]](build(**full()))
        # everything but the checksum rule has a checksum that fits what is in the file
        if rest[1] not in ("checksum", "truncated", "one-byte-more"):
            data = seal(data)
    else:
        src = rest[0] if rest else "-"
        with (sys.stdin if src == "-" else open(src, encoding="utf-8")) as f:
            data = build(**json.load(f))
    write(out, data)


if __name__ == "__main__":
    main(sys.argv[1:])

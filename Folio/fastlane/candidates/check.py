#!/usr/bin/env python3
"""Checks a candidate listing against App Store Connect's limits.

Usage: check.py <candidate-dir>. The upload lane reads fastlane/metadata,
never this folder, so nothing here can go live by itself.
"""
import os
import re
import sys

LIMITS = {"name": 30, "subtitle": 30, "promotional_text": 170, "description": 4000, "release_notes": 4000}
KEYWORD_BYTES = 100


def main(root):
    bad = 0
    for locale in sorted(d for d in os.listdir(root) if os.path.isfile(os.path.join(root, d, "name.txt"))):
        text = {f[:-4]: open(os.path.join(root, locale, f), encoding="utf-8").read().strip() for f in os.listdir(os.path.join(root, locale)) if f.endswith(".txt")}
        for key, limit in LIMITS.items():
            ok = 0 < len(text[key]) <= limit
            bad += not ok
            print(f"{'ok ' if ok else 'BAD'} {locale} {key}: {len(text[key])}/{limit}")
        size = len(text["keywords"].encode("utf-8"))
        words = text["keywords"].split(",")
        shown = (text["name"] + " " + text["subtitle"]).lower()
        repeated = [w for w in words if w.lower() in re.findall(r"[a-z0-9]+", shown) or (not w.isascii() and w in shown)]
        ok = size <= KEYWORD_BYTES and not repeated and len(set(words)) == len(words)
        bad += not ok
        print(f"{'ok ' if ok else 'BAD'} {locale} keywords: {size}/{KEYWORD_BYTES} bytes, repeated in the title: {repeated or 'none'}")
    for line in open(os.path.join(root, "purchases.md"), encoding="utf-8"):
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if len(cells) == 4 and cells[0].startswith("com."):
            ok = len(cells[2]) <= 30 and len(cells[3]) <= 45
            bad += not ok
            print(f"{'ok ' if ok else 'BAD'} {cells[1]} {cells[2]}: {len(cells[2])}/30, {len(cells[3])}/45")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))

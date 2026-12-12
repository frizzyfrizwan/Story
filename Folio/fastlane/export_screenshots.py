#!/usr/bin/env python3
"""Copy the screenshots UI tests attached to an .xcresult into a folder.

Usage: export_screenshots.py <exported-attachments-dir> <output-dir>

Run `xcrun xcresulttool export attachments --path X.xcresult --output-path DIR`
first; this turns "01-brief_0_<UUID>.png" into "01-brief.png".
"""
import json
import os
import re
import shutil
import sys


def main(source: str, output: str) -> int:
    os.makedirs(output, exist_ok=True)
    manifest_path = os.path.join(source, "manifest.json")
    copied = 0
    if os.path.exists(manifest_path):
        with open(manifest_path) as handle:
            manifest = json.load(handle)
        entries = manifest if isinstance(manifest, list) else manifest.get("attachments", [])
        for entry in entries:
            attachments = entry.get("attachments", [entry]) if isinstance(entry, dict) else []
            for attachment in attachments:
                exported = attachment.get("exportedFileName")
                # Failing tests attach text reports too; keep only images.
                if not exported or not exported.lower().endswith((".png", ".jpg", ".jpeg", ".heic")):
                    continue
                name = attachment.get("suggestedHumanReadableName") or exported
                name = re.sub(r"_\d+_[0-9A-Fa-f-]{36}", "", name)
                if not name.lower().endswith((".png", ".jpg", ".jpeg")):
                    name += ".png"
                path = os.path.join(source, exported)
                if os.path.exists(path):
                    shutil.copy(path, os.path.join(output, name))
                    copied += 1
    print(f"copied {copied} screenshots to {output}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], sys.argv[2]))

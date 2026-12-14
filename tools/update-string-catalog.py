#!/usr/bin/env python3
"""Fills Nimopad/Resources/Localizable.xcstrings with every interface string the compiler
found in the last build (String(localized:) and SwiftUI text). Xcode does this by itself when
you build in Xcode; this does the same after a command-line build:

    xcodebuild build -project Nimopad.xcodeproj -scheme Nimopad -derivedDataPath <DD>
    tools/update-string-catalog.py <DD>

Translations already in the catalog are kept; strings no longer in the code are marked stale.
"""
import json, pathlib, sys

dd = pathlib.Path(sys.argv[1])
catalog_path = pathlib.Path(__file__).resolve().parent.parent / "Nimopad/Resources/Localizable.xcstrings"
found = {}
for path in dd.glob("Build/Intermediates.noindex/Nimopad.build/*/Nimopad.build/Objects-normal/*/*.stringsdata"):
    data = json.loads(path.read_text())
    for entry in data.get("tables", {}).get("Localizable", []):
        found.setdefault(entry["key"], entry.get("comment", ""))
if not found:
    sys.exit("No extracted strings found: build first (SWIFT_EMIT_LOC_STRINGS=YES).")

catalog = json.loads(catalog_path.read_text())
strings = catalog.setdefault("strings", {})
for key, comment in found.items():
    entry = strings.setdefault(key, {})
    entry.pop("extractionState", None)
    if comment: entry["comment"] = comment
for key, entry in strings.items():
    if key not in found: entry["extractionState"] = "stale"
catalog["strings"] = dict(sorted(strings.items(), key=lambda item: item[0].lower()))
catalog_path.write_text(json.dumps(catalog, indent=2, ensure_ascii=False, separators=(",", " : ")) + "\n")
print(f"{len(found)} strings in {catalog_path.name}")

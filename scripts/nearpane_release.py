#!/usr/bin/env python3
"""Keep the Windows and macOS package versions in step with the release tag."""

import argparse
import re
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
VERSION = r"(?:0|[1-9][0-9]{0,3})\.(?:0|[1-9][0-9]{0,3})\.(?:0|[1-9][0-9]{0,3})"
FILES = (
    ("Cargo.toml", r'(?m)^(name = "rustdesk"\nversion = ")(' + VERSION + r')(")$'),
    ("Cargo.lock", r'(?m)^(name = "rustdesk"\nversion = ")(' + VERSION + r')(")$'),
    ("flutter/pubspec.yaml", r"(?m)^(version: )(" + VERSION + r")(\+[0-9]+)$"),
)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("check", "prepare"))
    parser.add_argument("tag", help="Stable version tag, such as v2.1.0")
    options = parser.parse_args()
    if not re.fullmatch("v" + VERSION, options.tag):
        parser.error("use a stable tag in the form vMAJOR.MINOR.PATCH")
    version = options.tag[1:]
    major, minor, patch = tuple(map(int, version.split(".")))
    if major > 255 or minor > 255 or patch > 9999:
        parser.error("version must fit in the Windows installer version fields")
    notes = ROOT / "docs" / "releases" / f"{options.tag}.md"
    files = []
    for name, pattern in FILES:
        path = ROOT / name
        text = path.read_text(encoding="utf-8")
        matches = list(re.finditer(pattern, text))
        if len(matches) != 1:
            parser.error(f"expected one package version in {name}")
        match = matches[0]
        if options.action == "check" and match[2] != version:
            parser.error(f"{name} declares {match[2]}, expected {version}")
        files.append((path, text, match))
    if options.action == "check":
        if not notes.is_file() or not notes.read_text(encoding="utf-8").strip():
            parser.error(f"write release notes in {notes.relative_to(ROOT)}")
        print(f"{options.tag} versions and release notes verified.")
        return
    if len({entry[2][2] for entry in files}) != 1:
        parser.error("package versions must agree before preparing a release")
    current = tuple(map(int, files[0][2][2].split(".")))
    if (major, minor, patch) <= current:
        parser.error("the new version must be greater than the current version")
    for path, text, match in files:
        suffix = match[3]
        if path.name == "pubspec.yaml":
            suffix = f"+{int(suffix[1:]) + 1}"
        updated = text[:match.start()] + match[1] + version + suffix + text[match.end():]
        path.write_text(updated, encoding="utf-8")
    print(f"Prepared {options.tag}. Write the release notes in {notes.relative_to(ROOT)}.")


if __name__ == "__main__":
    main()

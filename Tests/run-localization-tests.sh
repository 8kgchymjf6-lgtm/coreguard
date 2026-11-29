#!/bin/bash

set -euo pipefail

PROJECT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

cd "$PROJECT_DIR"

python3 - <<'PYTHON'
from pathlib import Path
from collections import Counter
import re
import subprocess
import json

languages = {
    "da", "de", "es", "fr", "it", "ja",
    "nb", "nl", "pt", "sv", "zh-Hans"
}

files = {
    p.parent.stem: p
    for p in Path("Resources").glob(
        "*.lproj/Localizable.strings"
    )
}

assert set(files) == languages, (
    "Unexpected localization inventory",
    sorted(languages - set(files)),
    sorted(set(files) - languages)
)

key_pattern = re.compile(
    r'^[ \t]*"((?:\\.|[^"\\])*)"[ \t]*=',
    re.MULTILINE
)

format_pattern = re.compile(
    r'%(?:%|(?:\d+\$)?'
    r'[-+#0 ]*\d*(?:\.\d+)?'
    r'(?:hh|ll|[hlLzjt])?'
    r'[@diuoxXfFeEgGaAcCsSp])'
)

def placeholders(text):
    return format_pattern.findall(text)

def read_strings(path):
    raw = path.read_text(encoding="utf-8")

    duplicates = [
        key for key, count
        in Counter(key_pattern.findall(raw)).items()
        if count > 1
    ]

    assert not duplicates, (
        str(path), "Duplicate keys", duplicates
    )

    subprocess.run(
        ["/usr/bin/plutil", "-lint", str(path)],
        check=True,
        stdout=subprocess.DEVNULL
    )

    result = subprocess.run(
        [
            "/usr/bin/plutil",
            "-convert", "json",
            "-o", "-", str(path)
        ],
        check=True,
        capture_output=True,
        text=True
    )

    entries = json.loads(result.stdout)

    assert isinstance(entries, dict), path
    assert len(entries) == len(
        key_pattern.findall(raw)
    ), ("Unrecognized entry format", str(path))

    for key, value in entries.items():
        assert key.strip(), ("Empty key", str(path))
        assert isinstance(value, str), (path, key)
        assert value.strip(), (
            "Empty translation", str(path), key
        )

        assert placeholders(key) == placeholders(value), (
            "Format placeholder mismatch",
            str(path),
            key,
            placeholders(key),
            placeholders(value)
        )

    return entries

reference = set(read_strings(files["da"]))
assert reference, "Empty reference localization"

source_key_pattern = re.compile(
    r'CoreGuardStrings\s*\.\s*(?:localized|format)'
    r'\s*\(\s*"((?:\\.|[^"\\])*)"\s*(?=[,)])',
    re.MULTILINE
)

source_keys = {}

for path in sorted(Path("Sources").rglob("*.swift")):
    content = path.read_text(encoding="utf-8")

    for match in source_key_pattern.finditer(content):
        key = match.group(1)
        line = content.count("\n", 0, match.start()) + 1
        source_keys.setdefault(key, []).append(
            f"{path}:{line}"
        )

assert source_keys, "No Swift localization keys detected"

missing = set(source_keys) - reference

if missing:
    for key in sorted(missing):
        print(f"Missing source localization: {key}")
        for location in source_keys[key]:
            print(f"  {location}")

assert not missing, "Missing Swift source localization keys"

print(f"Validated direct Swift localization keys: {len(source_keys)}")


total = 0

for language, path in sorted(files.items()):
    entries = read_strings(path)
    keys = set(entries)

    assert keys == reference, (
        language,
        "Missing", sorted(reference - keys),
        "Extra", sorted(keys - reference)
    )

    total += len(entries)

    print(
        f"{language:10} "
        f"{len(entries):3} keys | OK"
    )

print()
print(f"Validated languages: {len(files)}")
print(f"Keys per language: {len(reference)}")
print(f"Total translations: {total}")
print("CoreGuard localization checks passed.")
PYTHON

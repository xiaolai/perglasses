#!/usr/bin/env python3
"""Verify Perglasses Localizable.xcstrings completeness, format specifiers, and Info.plist locales."""
from __future__ import annotations

import json
import pathlib
import plistlib
import re
import sys

TIER1_LOCALES = ("en", "zh-Hans", "zh-Hant", "ja", "ko", "de", "fr", "es", "ar")
L10N_CALL_RE = re.compile(r'(?:L10n|LauncherL10n)\.(?:tr|fmt)\(\s*"((?:[^"\\]|\\.)*)"')
RAW_FLASH_RE = re.compile(r'\bflash\(\s*"((?:[^"\\]|\\.)*)"')


def extract_specifiers(text: str) -> list[str]:
    """Extract canonical sorted printf specifiers, normalizing positional %1$@ and ignoring %%."""
    specs: list[str] = []
    i = 0
    n = len(text)
    while i < n:
        if text[i] == "%":
            if i + 1 < n and text[i + 1] == "%":
                i += 2
                continue
            j = i + 1
            k = j
            while k < n and text[k].isdigit():
                k += 1
            if k > j and k < n and text[k] == "$":
                j = k + 1
            spec = "%"
            while j < n and text[j] in "+- #0":
                spec += text[j]
                j += 1
            while j < n and (text[j].isdigit() or text[j] == "."):
                spec += text[j]
                j += 1
            while j < n and text[j] in "lhjzt":
                spec += text[j]
                j += 1
            if j < n and text[j] in "@diuoxXfFeEgGaAcsp":
                spec += text[j]
                specs.append(spec)
                i = j + 1
                continue
        i += 1
    return sorted(specs)


def extract_code_keys(sources_dirs: list[pathlib.Path]) -> tuple[set[str], list[str]]:
    keys: set[str] = set()
    raw_flash_violations: list[str] = []
    for sources_dir in sources_dirs:
        if not sources_dir.is_dir():
            continue
        for swift_file in sorted(sources_dir.rglob("*.swift")):
            content = swift_file.read_text(encoding="utf-8")
            for match in L10N_CALL_RE.finditer(content):
                raw = match.group(1)
                decoded = (
                    raw.replace(r'\"', '"')
                    .replace(r"\n", "\n")
                    .replace(r"\t", "\t")
                    .replace(r"\\", "\\")
                )
                keys.add(decoded)
            for match in RAW_FLASH_RE.finditer(content):
                line_no = content.count("\n", 0, match.start()) + 1
                raw_flash_violations.append(f"{swift_file.name}:{line_no}: raw unlocalized flash(\"{match.group(1)}\")")
    return keys, raw_flash_violations


def main() -> int:
    repo_root = pathlib.Path(__file__).resolve().parent.parent
    catalog_path = repo_root / "Sources/PerglassesApp/Resources/Localizable.xcstrings"
    sources_dirs = [
        repo_root / "Sources/PerglassesApp",
        repo_root / "Sources/PerglassesLauncher",
    ]
    plist_path = repo_root / "Resources/Info.plist"

    errors: list[str] = []

    if not catalog_path.is_file():
        print(f"ERROR: missing catalog at {catalog_path}", file=sys.stderr)
        return 1

    catalog = json.loads(catalog_path.read_text(encoding="utf-8"))
    if catalog.get("sourceLanguage") != "en":
        errors.append(f"sourceLanguage must be 'en', got {catalog.get('sourceLanguage')!r}")

    strings = catalog.get("strings")
    if not isinstance(strings, dict) or not strings:
        errors.append("catalog has no 'strings' entries")
        strings = {}

    code_keys, raw_flash_violations = extract_code_keys(sources_dirs)
    for violation in raw_flash_violations:
        errors.append(violation)
    catalog_keys = set(strings.keys())

    missing_in_catalog = sorted(code_keys - catalog_keys)
    if missing_in_catalog:
        errors.append(
            f"{len(missing_in_catalog)} code key(s) missing from Localizable.xcstrings: {missing_in_catalog[:5]}"
        )

    missing_translations = 0
    empty_translations = 0
    spec_mismatches = 0

    for key, entry in strings.items():
        locs = entry.get("localizations", {})
        en_specs = extract_specifiers(key)
        for locale in TIER1_LOCALES:
            loc_obj = locs.get(locale)
            if not isinstance(loc_obj, dict):
                missing_translations += 1
                if missing_translations <= 10:
                    errors.append(f"missing {locale!r} translation for key {key!r}")
                continue
            unit = loc_obj.get("stringUnit", {})
            value = unit.get("value")
            if not isinstance(value, str) or not value.strip():
                empty_translations += 1
                if empty_translations <= 10:
                    errors.append(f"empty {locale!r} translation for key {key!r}")
                continue
            loc_specs = extract_specifiers(value)
            if loc_specs != en_specs:
                spec_mismatches += 1
                if spec_mismatches <= 10:
                    errors.append(
                        f"specifier mismatch in {locale!r} for {key!r}: expected {en_specs}, got {loc_specs} ({value!r})"
                    )

    if plist_path.is_file():
        plist = plistlib.loads(plist_path.read_bytes())
        cf_locs = plist.get("CFBundleLocalizations", [])
        for locale in TIER1_LOCALES:
            if locale not in cf_locs:
                errors.append(f"Resources/Info.plist CFBundleLocalizations missing {locale!r}")
    else:
        errors.append(f"missing {plist_path}")

    if errors:
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        print(
            f"FAILED: {len(errors)} error(s) (missing={missing_translations}, empty={empty_translations}, spec_mismatches={spec_mismatches})",
            file=sys.stderr,
        )
        return 1

    print(
        f"OK: {len(catalog_keys)} keys verified across {len(TIER1_LOCALES)} locales "
        f"({len(catalog_keys) * len(TIER1_LOCALES)} string units, {len(code_keys)} code keys, "
        f"0 missing, 0 empty, 0 format-specifier mismatches)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

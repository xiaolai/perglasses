#!/usr/bin/env python3
"""Render and EdDSA-sign a Sparkle 2.x appcast.xml for a notarized Perglasses DMG."""

from __future__ import annotations

import argparse
from email.utils import formatdate
import os
from pathlib import Path
import re
import subprocess
import sys
from xml.sax.saxutils import escape

DEFAULT_FEED_URL = "https://xiaolai.github.io/perglasses/appcast.xml"
DEFAULT_REPO = "xiaolai/perglasses"
DEFAULT_ACCOUNT = "perglasses-updates"
DEFAULT_MIN_SYSTEM_VERSION = "14.0"


def find_sign_update(repo_root: Path, explicit: str | None) -> Path:
    candidates: list[Path] = []
    if explicit:
        candidates.append(Path(explicit))
    candidates.extend([
        repo_root / ".build/artifacts/sparkle/Sparkle/bin/sign_update",
        repo_root.parent.parent / ".build/artifacts/sparkle/Sparkle/bin/sign_update",
    ])
    for cand in candidates:
        if cand.is_file() and os.access(cand, os.X_OK):
            return cand
    raise FileNotFoundError(
        "Sparkle sign_update binary not found. Run `swift build` first or pass --sign-update."
    )


def sign_dmg(sign_update_bin: Path, dmg_path: Path, account: str, ed_key_file: str | None) -> tuple[str, int]:
    cmd = [str(sign_update_bin)]
    if ed_key_file:
        cmd.extend(["--ed-key-file", ed_key_file])
    else:
        cmd.extend(["--account", account])
    cmd.append(str(dmg_path))
    out = subprocess.check_output(cmd, text=True).strip()
    sig_match = re.search(r'sparkle:edSignature="([^"]+)"', out)
    len_match = re.search(r'length="([0-9]+)"', out)
    if not sig_match or not len_match:
        raise RuntimeError(f"Unexpected sign_update output: {out!r}")
    signature = sig_match.group(1)
    length = int(len_match.group(1))
    actual_size = dmg_path.stat().st_size
    if length != actual_size:
        raise RuntimeError(f"Signed length ({length}) != actual DMG size ({actual_size})")

    verify_cmd = [str(sign_update_bin), "--verify"]
    if ed_key_file:
        verify_cmd.extend(["--ed-key-file", ed_key_file])
    else:
        verify_cmd.extend(["--account", account])
    verify_cmd.extend([str(dmg_path), signature])
    subprocess.run(verify_cmd, check=True, stdout=subprocess.DEVNULL)
    return signature, length


def render_appcast_xml(
    *,
    version: str,
    build: str,
    enclosure_url: str,
    ed_signature: str,
    length: int,
    feed_url: str = DEFAULT_FEED_URL,
    release_notes_url: str | None = None,
    min_system_version: str = DEFAULT_MIN_SYSTEM_VERSION,
    pub_date: str | None = None,
) -> str:
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?", version):
        raise ValueError(f"Invalid semver version: {version!r}")
    if not re.fullmatch(r"[1-9][0-9]*", build):
        raise ValueError(f"Invalid numeric build number: {build!r}")
    if length <= 0:
        raise ValueError(f"Invalid enclosure byte length: {length!r}")
    if not ed_signature.strip():
        raise ValueError("sparkle:edSignature must be non-empty")

    pub_date_str = pub_date or formatdate(usegmt=True)
    notes_line = (
        f"      <sparkle:releaseNotesLink>{escape(release_notes_url)}</sparkle:releaseNotesLink>\n"
        if release_notes_url
        else ""
    )
    return (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/">\n'
        "  <channel>\n"
        "    <title>Perglasses Updates</title>\n"
        f"    <link>{escape(feed_url)}</link>\n"
        "    <description>Signed macOS release feed for Perglasses.</description>\n"
        "    <language>en</language>\n"
        "    <item>\n"
        f"      <title>Perglasses {escape(version)}</title>\n"
        f"      <pubDate>{escape(pub_date_str)}</pubDate>\n"
        f"{notes_line}"
        f"      <sparkle:minimumSystemVersion>{escape(min_system_version)}</sparkle:minimumSystemVersion>\n"
        "      <enclosure\n"
        f'        url="{escape(enclosure_url)}"\n'
        f'        sparkle:version="{escape(build)}"\n'
        f'        sparkle:shortVersionString="{escape(version)}"\n'
        f'        sparkle:edSignature="{escape(ed_signature)}"\n'
        f'        length="{length}"\n'
        '        type="application/octet-stream"\n'
        "      />\n"
        "    </item>\n"
        "  </channel>\n"
        "</rss>\n"
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Sign a Perglasses DMG with Sparkle EdDSA and render site/appcast.xml.")
    parser.add_argument("--version", required=True, help="Short semver string (e.g. 0.5.1)")
    parser.add_argument("--build", required=True, help="Numeric CFBundleVersion (e.g. 7)")
    parser.add_argument("--dmg", required=True, help="Path to notarized Perglasses-<ver>-macos-arm64.dmg")
    parser.add_argument("--url", help="Public HTTPS download URL for the DMG")
    parser.add_argument("--repo", default=DEFAULT_REPO, help="GitHub repo owner/name")
    parser.add_argument("--feed-url", default=DEFAULT_FEED_URL, help="Live HTTPS SUFeedURL")
    parser.add_argument("--release-notes-url", help="Public release notes URL")
    parser.add_argument("--min-system-version", default=DEFAULT_MIN_SYSTEM_VERSION)
    parser.add_argument("--account", default=DEFAULT_ACCOUNT, help="macOS Keychain account for Sparkle EdDSA key")
    parser.add_argument("--ed-key-file", help="Optional private key file path (overrides Keychain lookup)")
    parser.add_argument("--sign-update", help="Explicit path to Sparkle sign_update binary")
    parser.add_argument("--out", default="site/appcast.xml", help="Output appcast XML path")
    args = parser.parse_args(argv)

    repo_root = Path(__file__).resolve().parent.parent
    dmg_path = Path(args.dmg).resolve()
    if not dmg_path.is_file():
        print(f"FAIL: DMG not found: {dmg_path}", file=sys.stderr)
        return 1

    sign_update_bin = find_sign_update(repo_root, args.sign_update)
    ed_signature, length = sign_dmg(sign_update_bin, dmg_path, args.account, args.ed_key_file)

    enclosure_url = (
        args.url
        or f"https://github.com/{args.repo}/releases/download/v{args.version}/{dmg_path.name}"
    )
    release_notes_url = (
        args.release_notes_url
        or f"https://github.com/{args.repo}/releases/tag/v{args.version}"
    )
    xml_text = render_appcast_xml(
        version=args.version,
        build=args.build,
        enclosure_url=enclosure_url,
        ed_signature=ed_signature,
        length=length,
        feed_url=args.feed_url,
        release_notes_url=release_notes_url,
        min_system_version=args.min_system_version,
    )
    out_path = Path(args.out)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(xml_text, encoding="utf-8")
    print(f"OK: wrote signed appcast {out_path} (version={args.version}, build={args.build}, length={length})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

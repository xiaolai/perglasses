#!/usr/bin/env python3
"""Machine-checked Perglasses Feature Ledger verifier and deterministic Markdown renderer.

Usage:
  python3 scripts/verify-feature-ledger.py --check [--json]
  python3 scripts/verify-feature-ledger.py --sync-doc
"""

from __future__ import annotations

import argparse
import json
import os
import plistlib
import re
import sys
from pathlib import Path
from typing import Any

EXPECTED_SURFACES = [
    "spotlight_panel",
    "main_window",
    "settings_ui",
    "cli",
    "xpc_broker",
    "mcp_server",
    "xag_deep_search",
    "packaging_dist",
]

SURFACE_LABELS = {
    "spotlight_panel": "Spotlight Panel",
    "main_window": "Main Window",
    "settings_ui": "Settings & Menu Bar",
    "cli": "CLI (`perglasses`)",
    "xpc_broker": "XPC Broker (`perglasses-control`)",
    "mcp_server": "MCP Server (7 Tools)",
    "xag_deep_search": "XAG Deep Search",
    "packaging_dist": "Packaging, CI & Quality",
}

VALID_STATUSES = {"shipped", "partial", "missing", "na"}
CAPABILITY_ID_RE = re.compile(r"^FEAT-[A-Z]+-[0-9]{2}$")

# Kept inside verifier constants so contracts/feature-ledger.json & docs/FEATURE_LEDGER.md have zero forbidden literals.
FORBIDDEN_LEGACY_PATTERNS = ("digup", "dig_up", "dig-up", "arahim", "abdurrahim")
CONDITIONAL_LEGACY_PATTERN = "saltus"

SKIP_DIRS = {".git", ".build", ".swiftpm", "Vendor", "build.noindex", ".wt", ".dev", "__pycache__", ".venv"}
BINARY_EXTS = {
    ".png", ".jpg", ".jpeg", ".gif", ".icns", ".ico", ".heic", ".tiff", ".webp", ".avif",
    ".ts", ".wav", ".mp4", ".mov", ".car", ".a", ".dylib", ".o", ".zip", ".pdf", ".woff2",
}
SELF_EXEMPT_FILES = {
    "scripts/verify-feature-ledger.py",
    "scripts/test_verify_feature_ledger.py",
}


def _is_safe_relpath(repo_root: Path, rel: str) -> tuple[bool, Path | None, str | None]:
    if not isinstance(rel, str) or not rel.strip():
        return False, None, "path must be a non-empty string"
    if rel.startswith("/") or "\\" in rel:
        return False, None, f"unsafe path '{rel}' (must be repo-relative POSIX)"
    parts = Path(rel).parts
    if any(p in ("..", "") for p in parts):
        return False, None, f"unsafe path traversal in '{rel}'"
    for p in parts:
        low = p.lower()
        if low == ".env" or low.startswith(".env.") or "credential" in low:
            return False, None, f"forbidden secret-like path segment in '{rel}'"
    resolved_root = repo_root.resolve()
    candidate = (repo_root / rel).resolve()
    try:
        candidate.relative_to(resolved_root)
    except ValueError:
        return False, None, f"path '{rel}' escapes repository root"
    return True, candidate, None


def _parse_package_swift_targets(package_text: str) -> tuple[list[str], list[str]]:
    source_targets = re.findall(
        r"\.(?:systemLibrary|target|executableTarget)\s*\(\s*name:\s*\"([^\"]+)\"",
        package_text,
    )
    test_targets = re.findall(
        r"\.testTarget\s*\(\s*name:\s*\"([^\"]+)\"",
        package_text,
    )
    return source_targets, test_targets


def _strip_swift_comments(text: str) -> str:
    """Strip Swift // and /* */ comments while preserving string literals."""
    out: list[str] = []
    i = 0
    n = len(text)
    in_str = False
    while i < n:
        ch = text[i]
        if in_str:
            out.append(ch)
            if ch == "\\" and i + 1 < n:
                out.append(text[i + 1])
                i += 2
                continue
            if ch == '"':
                in_str = False
            i += 1
            continue
        if ch == '"':
            in_str = True
            out.append(ch)
            i += 1
            continue
        if ch == "/" and i + 1 < n and text[i + 1] == "/":
            while i < n and text[i] != "\n":
                i += 1
            continue
        if ch == "/" and i + 1 < n and text[i + 1] == "*":
            i += 2
            while i + 1 < n and not (text[i] == "*" and text[i + 1] == "/"):
                i += 1
            i += 2
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def _extract_brace_block(text: str, start_brace: int) -> str:
    depth = 0
    for i in range(start_brace, len(text)):
        if text[i] == "{":
            depth += 1
        elif text[i] == "}":
            depth -= 1
            if depth == 0:
                return text[start_brace + 1 : i]
    return text[start_brace + 1 :]


def _parse_cli_commands(main_swift: str) -> list[str]:
    clean = _strip_swift_comments(main_swift)
    m = re.search(r"switch\s+command\s*\{", clean)
    if not m:
        return []
    body = _extract_brace_block(clean, m.end() - 1)
    cmds: list[str] = []
    for line in body.splitlines():
        cm = re.match(r"^\s*case\s+([^:]+):", line)
        if cm:
            cmds.extend(re.findall(r'"([^"]+)"', cm.group(1)))
    return cmds


def _parse_mcp_tools(mcp_swift: str) -> list[str]:
    clean = _strip_swift_comments(mcp_swift)
    m = re.search(r"static\s+var\s+toolDefinitions\b[^{]*\{", clean)
    block = _extract_brace_block(clean, m.end() - 1) if m else clean
    return re.findall(r'"name"\s*:\s*"([^"]+)"', block)


def _parse_xpc_operations(broker_swift: str) -> list[str]:
    clean = _strip_swift_comments(broker_swift)
    m = re.search(r"switch\s+request\.tool\s*\{", clean)
    if not m:
        return []
    block = _extract_brace_block(clean, m.end() - 1)
    ops: list[str] = []
    in_ui_act = False
    inner_depth = 0
    for line in block.splitlines():
        stripped = line.strip()
        if not in_ui_act and stripped.startswith('case "ui_act":'):
            in_ui_act = True
            inner_depth = 0
            continue
        if in_ui_act:
            inner_depth += stripped.count("{") - stripped.count("}")
            cm = re.match(r'^case\s+"([^"]+)"\s*:\s*operation\s*=', stripped)
            if cm:
                ops.append(f"ui_act:{cm.group(1)}")
            if inner_depth <= 0 and "}" in stripped:
                in_ui_act = False
            continue
        cm = re.match(r'^case\s+"([^"]+)"\s*:\s*operation\s*=', stripped)
        if cm:
            ops.append(cm.group(1))
    return ops


def _parse_settings_tabs(settings_swift: str) -> list[str]:
    m = re.search(r"enum\s+SettingsTab\b[^{]*\{(.*?)var\s+title", settings_swift, re.DOTALL)
    if not m:
        return []
    block = m.group(1)
    tabs: list[str] = []
    for line in block.splitlines():
        stripped = line.strip()
        if stripped.startswith("case "):
            rest = stripped[len("case "):]
            for item in rest.split(","):
                name = item.strip().split("=")[0].strip()
                if name:
                    tabs.append(name)
    return tabs


def _scan_legacy_guard(repo_root: Path, allowlist: list[dict[str, Any]]) -> tuple[list[str], dict[str, Any]]:
    errors: list[str] = []
    allow_map: dict[str, int] = {}
    for entry in allowlist:
        rel = entry.get("file", "")
        max_m = entry.get("max_matches", 0)
        ok, _, err = _is_safe_relpath(repo_root, rel)
        if not ok:
            errors.append(f"legacy_migration_allowlist invalid entry: {err}")
            continue
        allow_map[rel] = int(max_m)

    forbidden_re = re.compile(r"(?:" + "|".join(re.escape(p) for p in FORBIDDEN_LEGACY_PATTERNS) + r")", re.IGNORECASE)
    conditional_re = re.compile(re.escape(CONDITIONAL_LEGACY_PATTERN), re.IGNORECASE)

    forbidden_hits = 0
    conditional_hits_total = 0
    allowlisted_matches: dict[str, int] = {}

    for dirpath, dirnames, filenames in os.walk(repo_root):
        dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS)
        for fname in sorted(filenames):
            low_name = fname.lower()
            if fname == ".git" or low_name == ".env" or low_name.startswith(".env.") or "credential" in low_name:
                continue
            fpath = Path(dirpath) / fname
            if fpath.is_symlink():
                continue
            if fpath.suffix.lower() in BINARY_EXTS:
                continue
            rel = fpath.relative_to(repo_root).as_posix()
            if rel in SELF_EXEMPT_FILES:
                continue
            try:
                text = fpath.read_text(encoding="utf-8")
            except (UnicodeDecodeError, OSError):
                continue

            f_matches = forbidden_re.findall(text)
            if f_matches:
                forbidden_hits += len(f_matches)
                errors.append(f"Forbidden legacy token(s) {sorted(set(m.lower() for m in f_matches))} found in {rel}")

            c_matches = conditional_re.findall(text)
            if c_matches:
                count = len(c_matches)
                conditional_hits_total += count
                if rel in allow_map:
                    allowlisted_matches[rel] = count
                    if count > allow_map[rel]:
                        errors.append(
                            f"Allowlisted legacy migration file {rel} has {count} matches (max_matches={allow_map[rel]})"
                        )
                else:
                    errors.append(f"Unallowlisted legacy token '{CONDITIONAL_LEGACY_PATTERN}' ({count} match(es)) found in {rel}")

    summary = {
        "forbidden_hits": forbidden_hits,
        "allowlisted_files": len(allow_map),
        "allowlisted_matches": allowlisted_matches,
        "conditional_hits_total": conditional_hits_total,
    }
    return errors, summary


def render_markdown(ledger: dict[str, Any], stats: dict[str, Any]) -> str:
    surfaces: list[str] = ledger["surfaces"]
    capabilities: list[dict[str, Any]] = ledger["capabilities"]
    src_count = len(ledger["swiftpm_targets"]["source"])
    test_count = len(ledger["swiftpm_targets"]["test"])

    cap_counts = stats["capability_counts"]
    lines: list[str] = [
        "<!-- AUTO-GENERATED by scripts/verify-feature-ledger.py --sync-doc. DO NOT EDIT BY HAND. -->",
        f"# {ledger['product']} Feature Ledger",
        "",
        "Machine-checked single source of truth generated deterministically from [`contracts/feature-ledger.json`](../contracts/feature-ledger.json).",
        "",
        "## Summary",
        "",
        f"- **Product / Version:** `{ledger['product']}` `{ledger['baseline_version']}` (`{ledger['bundle_identifier']}`)",
        f"- **XPC Control Mach Service:** `{ledger['xpc_mach_service']}`",
        f"- **Capabilities Tracked:** `{len(capabilities)}` (`{cap_counts['shipped']}` Shipped · `{cap_counts['partial']}` Partial · `{cap_counts['missing']}` Planned across `{len(surfaces)}` surfaces)",
        f"- **SwiftPM Targets:** `{src_count}` source + `{test_count}` test",
        f"- **Bidirectional Surface Parity:** CLI `{stats['cli_count']}/{stats['cli_count']}` · MCP `{stats['mcp_count']}/{stats['mcp_count']}` · XPC ops `{stats['xpc_count']}/{stats['xpc_count']}` · Settings tabs `{stats['settings_tabs_count']}/{stats['settings_tabs_count']}`",
        f"- **Surface Cells:** `{stats['status_counts']['shipped']}` Shipped · `{stats['status_counts']['partial']}` Partial · `{stats['status_counts']['missing']}` Missing · `{stats['status_counts']['na']}` N/A",
        f"- **Legacy Guard:** `{stats['legacy_guard']['forbidden_hits']}` forbidden leaks · `{stats['legacy_guard']['allowlisted_files']}` allowlisted migration shim",
        "",
    ]

    # Group capabilities by domain preserving ledger order
    domains: list[str] = []
    by_domain: dict[str, list[dict[str, Any]]] = {}
    for cap in capabilities:
        dom = cap["domain"]
        if dom not in by_domain:
            domains.append(dom)
            by_domain[dom] = []
        by_domain[dom].append(cap)

    def format_cell(cell: dict[str, Any]) -> str:
        st = cell["status"]
        if st == "shipped":
            ev = cell.get("evidence", [])
            if ev:
                first = ev[0]
                fname = Path(first["file"]).name
                sym = first["symbol"].replace("|", "\\|")
                extra = f" (+{len(ev) - 1})" if len(ev) > 1 else ""
                return f"**Shipped** — `{fname}` (`{sym}`){extra}"
            return "**Shipped**"
        if st == "partial":
            track = cell.get("tracking_task", "")
            reason = cell.get("waiver_reason", "").replace("|", "\\|")
            return f"**Partial** [`{track}`]: {reason}"
        if st == "missing":
            track = cell.get("tracking_task", "")
            reason = cell.get("waiver_reason", "").replace("|", "\\|")
            return f"**Missing** [`{track}`]: {reason}"
        return "N/A"

    headers = ["ID", "Milestone", "Capability"] + [SURFACE_LABELS[s] for s in surfaces]
    sep = ["---"] * len(headers)

    for idx, dom in enumerate(domains, start=1):
        lines.append(f"## Domain {idx} — {dom}")
        lines.append("")
        lines.append("| " + " | ".join(headers) + " |")
        lines.append("| " + " | ".join(sep) + " |")
        for cap in by_domain[dom]:
            row = [
                f"`{cap['id']}`",
                f"`{cap['milestone']}`",
                cap["name"].replace("|", "\\|"),
            ] + [format_cell(cap["surfaces"][s]) for s in surfaces]
            lines.append("| " + " | ".join(row) + " |")
        lines.append("")

    # Tracked Gaps & Waivers
    lines.append("## Tracked Gaps & Waivers")
    lines.append("")
    lines.append("| Capability | Surface | Status | Tracking Task | Waiver Reason |")
    lines.append("| --- | --- | --- | --- | --- |")
    for cap in capabilities:
        for s in surfaces:
            cell = cap["surfaces"][s]
            if cell.get("status") in ("partial", "missing"):
                track = cell.get("tracking_task", "")
                reason = (cell.get("waiver_reason") or "").replace("|", "\\|")
                lines.append(
                    f"| `{cap['id']}` | {SURFACE_LABELS[s]} | **{cell['status'].title()}** "
                    f"| `{track}` | {reason} |"
                )
    lines.append("")

    lines.extend([
        "## Verification",
        "",
        "```bash",
        "python3 scripts/verify-feature-ledger.py --check",
        "python3 scripts/verify-feature-ledger.py --check --json",
        "python3 -m unittest scripts/test_verify_feature_ledger.py -v",
        "```",
        "",
    ])
    return "\n".join(lines)


def verify_ledger(
    repo_root: Path,
    ledger_path: Path,
    doc_path: Path,
    sync_doc: bool = False,
) -> tuple[bool, list[str], dict[str, Any]]:
    errors: list[str] = []

    if not ledger_path.is_file():
        return False, [f"Ledger file not found: {ledger_path}"], {}

    try:
        ledger = json.loads(ledger_path.read_text(encoding="utf-8"))
    except Exception as exc:
        return False, [f"Invalid JSON in {ledger_path}: {exc}"], {}
    if not isinstance(ledger, dict):
        return False, [f"Ledger root must be a JSON object in {ledger_path}"], {}

    # Gate 1: Schema & Bundle/XPC Metadata Consistency
    if ledger.get("schema_version") != 1:
        errors.append(f"schema_version must be 1, got {ledger.get('schema_version')!r}")

    surfaces = ledger.get("surfaces")
    if surfaces != EXPECTED_SURFACES:
        errors.append(f"surfaces must equal {EXPECTED_SURFACES}, got {surfaces!r}")

    baseline_version = str(ledger.get("baseline_version", ""))
    bundle_id = str(ledger.get("bundle_identifier", ""))
    xpc_service = str(ledger.get("xpc_mach_service", ""))

    info_plist_path = repo_root / "Resources/Info.plist"
    if info_plist_path.is_file():
        with info_plist_path.open("rb") as fh:
            info_plist = plistlib.load(fh)
        if info_plist.get("CFBundleShortVersionString") != baseline_version:
            errors.append(
                f"Info.plist CFBundleShortVersionString ({info_plist.get('CFBundleShortVersionString')!r}) "
                f"!= baseline_version ({baseline_version!r})"
            )
        if info_plist.get("CFBundleIdentifier") != bundle_id:
            errors.append(
                f"Info.plist CFBundleIdentifier ({info_plist.get('CFBundleIdentifier')!r}) "
                f"!= bundle_identifier ({bundle_id!r})"
            )
    else:
        errors.append("Missing Resources/Info.plist")

    app_ver_path = repo_root / "Sources/PerglassesCore/Metadata/AppVersionInfo.swift"
    if app_ver_path.is_file():
        ver_text = app_ver_path.read_text(encoding="utf-8")
        m = re.search(r'fallbackShortVersion\s*=\s*"([^"]+)"', ver_text)
        if not m or m.group(1) != baseline_version:
            errors.append(
                f"AppVersionInfo.fallbackShortVersion ({m.group(1) if m else None!r}) != baseline_version ({baseline_version!r})"
            )
    else:
        errors.append("Missing Sources/PerglassesCore/Metadata/AppVersionInfo.swift")

    xpc_plist_path = repo_root / "Resources/LaunchAgents/com.perglasses.app.control.plist"
    if xpc_plist_path.is_file():
        with xpc_plist_path.open("rb") as fh:
            xpc_plist = plistlib.load(fh)
        if xpc_plist.get("Label") != xpc_service:
            errors.append(f"LaunchAgent Label ({xpc_plist.get('Label')!r}) != xpc_mach_service ({xpc_service!r})")
        mach_services = xpc_plist.get("MachServices") or {}
        if mach_services.get(xpc_service) is not True:
            errors.append(f"LaunchAgent MachServices[{xpc_service!r}] is not True")
    else:
        errors.append("Missing Resources/LaunchAgents/com.perglasses.app.control.plist")

    proto_path = repo_root / "Sources/PerglassesControl/ControlProtocol.swift"
    if proto_path.is_file():
        proto_text = proto_path.read_text(encoding="utf-8")
        m = re.search(r'machServiceName\s*=\s*"([^"]+)"', proto_text)
        if not m or m.group(1) != xpc_service:
            errors.append(
                f"ControlXPCConstants.machServiceName ({m.group(1) if m else None!r}) != xpc_mach_service ({xpc_service!r})"
            )
    else:
        errors.append("Missing Sources/PerglassesControl/ControlProtocol.swift")

    # Gate 2: SwiftPM Target Completeness
    pkg_path = repo_root / "Package.swift"
    if pkg_path.is_file():
        pkg_src, pkg_test = _parse_package_swift_targets(pkg_path.read_text(encoding="utf-8"))
        ledger_src = ledger.get("swiftpm_targets", {}).get("source", [])
        ledger_test = ledger.get("swiftpm_targets", {}).get("test", [])
        if sorted(pkg_src) != sorted(ledger_src):
            errors.append(f"SwiftPM source target mismatch: Package.swift={pkg_src} vs ledger={ledger_src}")
        if sorted(pkg_test) != sorted(ledger_test):
            errors.append(f"SwiftPM test target mismatch: Package.swift={pkg_test} vs ledger={ledger_test}")
    else:
        errors.append("Missing Package.swift")

    # Gate 3: File, Symbol, Test & Waiver Anchor Verification
    capabilities = ledger.get("capabilities", [])
    seen_ids: set[str] = set()
    ledger_cli: set[str] = set()
    ledger_mcp: set[str] = set()
    ledger_xpc: set[str] = set()
    ledger_tabs: set[str] = set()
    status_counts = {"shipped": 0, "partial": 0, "missing": 0, "na": 0}
    capability_counts = {"shipped": 0, "partial": 0, "missing": 0}
    file_cache: dict[str, str] = {}

    def read_cached(rel: str) -> str | None:
        if rel in file_cache:
            return file_cache[rel]
        ok, resolved, err = _is_safe_relpath(repo_root, rel)
        if not ok or resolved is None:
            errors.append(err or f"invalid path {rel}")
            return None
        if not resolved.is_file():
            errors.append(f"Anchored file not found: {rel}")
            return None
        text = resolved.read_text(encoding="utf-8")
        file_cache[rel] = text
        return text

    for cap in capabilities:
        cid = cap.get("id", "")
        if not CAPABILITY_ID_RE.match(cid):
            errors.append(f"Invalid capability ID '{cid}'")
        if cid in seen_ids:
            errors.append(f"Duplicate capability ID '{cid}'")
        seen_ids.add(cid)

        ledger_cli.update(cap.get("cli_commands", []))
        ledger_mcp.update(cap.get("mcp_tools", []))
        ledger_xpc.update(cap.get("xpc_operations", []))
        ledger_tabs.update(cap.get("settings_tabs", []))

        for t_anchor in cap.get("tests", []):
            t_file = t_anchor.get("file", "")
            t_sym = t_anchor.get("symbol", "")
            if not t_file.startswith("Tests/"):
                errors.append(f"{cid}: test anchor '{t_file}' must reside under Tests/")
                continue
            text = read_cached(t_file)
            if text is not None:
                clean_test_text = _strip_swift_comments(text)
                if not t_sym or t_sym not in clean_test_text:
                    errors.append(f"{cid}: test symbol '{t_sym}' not found in active code of {t_file}")

        cap_surfaces = cap.get("surfaces", {})
        if set(cap_surfaces.keys()) != set(EXPECTED_SURFACES):
            errors.append(f"{cid}: surfaces keys mismatch ({sorted(cap_surfaces.keys())})")
            continue

        for s_key in EXPECTED_SURFACES:
            cell = cap_surfaces[s_key]
            st = cell.get("status")
            if st not in VALID_STATUSES:
                errors.append(f"{cid}.{s_key}: invalid status '{st}'")
                continue
            status_counts[st] += 1
            ev = cell.get("evidence", [])
            waiver = (cell.get("waiver_reason") or "").strip()
            tracking = (cell.get("tracking_task") or "").strip()

            if st in ("shipped", "partial"):
                if not ev:
                    errors.append(f"{cid}.{s_key}: status '{st}' requires non-empty evidence")
                for anchor in ev:
                    a_file = anchor.get("file", "")
                    a_sym = anchor.get("symbol", "")
                    # Skip checking docs/FEATURE_LEDGER.md before --sync-doc writes it
                    if sync_doc and a_file == doc_path.relative_to(repo_root).as_posix():
                        continue
                    text = read_cached(a_file)
                    if text is not None and (not a_sym or a_sym not in text):
                        errors.append(f"{cid}.{s_key}: symbol '{a_sym}' not found in {a_file}")

            if st in ("partial", "missing"):
                if not waiver:
                    errors.append(f"{cid}.{s_key}: status '{st}' requires non-empty waiver_reason")
                if not tracking:
                    errors.append(f"{cid}.{s_key}: status '{st}' requires non-empty tracking_task")

            if st == "missing" and ev:
                errors.append(f"{cid}.{s_key}: status 'missing' must have empty evidence")

            if st == "na":
                if ev:
                    errors.append(f"{cid}.{s_key}: status 'na' must have empty evidence")
                if not waiver:
                    errors.append(f"{cid}.{s_key}: status 'na' requires non-empty waiver_reason")

        cap_statuses = {cap_surfaces[s]["status"] for s in EXPECTED_SURFACES if s in cap_surfaces}
        if "partial" in cap_statuses or ("shipped" in cap_statuses and "missing" in cap_statuses):
            capability_counts["partial"] += 1
        elif "missing" in cap_statuses:
            capability_counts["missing"] += 1
        elif "shipped" in cap_statuses:
            capability_counts["shipped"] += 1

    # Gate 4: CLI Subcommand Completeness
    cli_main_path = repo_root / "Sources/PerglassesCLI/main.swift"
    code_cli = set(_parse_cli_commands(cli_main_path.read_text(encoding="utf-8"))) if cli_main_path.is_file() else set()
    if code_cli != ledger_cli:
        errors.append(
            f"CLI subcommand drift: missing_from_ledger={sorted(code_cli - ledger_cli)}, "
            f"extra_in_ledger={sorted(ledger_cli - code_cli)}"
        )

    # Gate 5: MCP Tool, XPC Operation & Settings Tab Completeness
    mcp_path = repo_root / "Sources/PerglassesCLI/MCP/MCPServer.swift"
    code_mcp = set(_parse_mcp_tools(mcp_path.read_text(encoding="utf-8"))) if mcp_path.is_file() else set()
    if code_mcp != ledger_mcp:
        errors.append(
            f"MCP tool drift: missing_from_ledger={sorted(code_mcp - ledger_mcp)}, "
            f"extra_in_ledger={sorted(ledger_mcp - code_mcp)}"
        )

    broker_path = repo_root / "Sources/PerglassesControlBroker/AXBroker.swift"
    code_xpc = set(_parse_xpc_operations(broker_path.read_text(encoding="utf-8"))) if broker_path.is_file() else set()
    if code_xpc != ledger_xpc:
        errors.append(
            f"XPC operation drift: missing_from_ledger={sorted(code_xpc - ledger_xpc)}, "
            f"extra_in_ledger={sorted(ledger_xpc - code_xpc)}"
        )

    settings_path = repo_root / "Sources/PerglassesApp/Settings/SettingsWindow.swift"
    code_tabs = set(_parse_settings_tabs(settings_path.read_text(encoding="utf-8"))) if settings_path.is_file() else set()
    if code_tabs != ledger_tabs:
        errors.append(
            f"Settings tab drift: missing_from_ledger={sorted(code_tabs - ledger_tabs)}, "
            f"extra_in_ledger={sorted(ledger_tabs - code_tabs)}"
        )

    # Gate 6: Forbidden Legacy Symbol Guard
    legacy_errors, legacy_summary = _scan_legacy_guard(repo_root, ledger.get("legacy_migration_allowlist", []))
    errors.extend(legacy_errors)

    stats = {
        "capabilities": len(capabilities),
        "capability_counts": capability_counts,
        "surfaces": len(EXPECTED_SURFACES),
        "cli_count": len(code_cli),
        "mcp_count": len(code_mcp),
        "xpc_count": len(code_xpc),
        "settings_tabs_count": len(code_tabs),
        "status_counts": status_counts,
        "legacy_guard": legacy_summary,
    }

    # Gate 7: Generated Markdown Drift Gate
    if surfaces == EXPECTED_SURFACES and all(set(c.get("surfaces", {}).keys()) == set(EXPECTED_SURFACES) for c in capabilities):
        rendered = render_markdown(ledger, stats)
        if sync_doc:
            doc_path.parent.mkdir(parents=True, exist_ok=True)
            doc_path.write_text(rendered, encoding="utf-8")
        else:
            if not doc_path.is_file():
                errors.append(f"Generated doc missing: {doc_path.relative_to(repo_root).as_posix()} (run with --sync-doc)")
            else:
                actual = doc_path.read_text(encoding="utf-8")
                if actual != rendered:
                    errors.append(
                        f"Generated doc drift in {doc_path.relative_to(repo_root).as_posix()} (run with --sync-doc)"
                    )

    return len(errors) == 0, errors, stats


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Verify Perglasses Feature Ledger and sync docs/FEATURE_LEDGER.md.")
    parser.add_argument("--check", action="store_true", help="Verify all 7 feature ledger gates (default).")
    parser.add_argument("--sync-doc", action="store_true", help="Regenerate docs/FEATURE_LEDGER.md deterministically.")
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parent.parent, help="Repository root.")
    parser.add_argument("--ledger", type=Path, default=None, help="Path to contracts/feature-ledger.json.")
    parser.add_argument("--out", type=Path, default=None, help="Path to docs/FEATURE_LEDGER.md.")
    parser.add_argument("--json", action="store_true", help="Output structured JSON report.")
    args = parser.parse_args(argv)

    repo_root = args.root.resolve()
    ledger_path = (args.ledger or (repo_root / "contracts/feature-ledger.json")).resolve()
    doc_path = (args.out or (repo_root / "docs/FEATURE_LEDGER.md")).resolve()

    ok, errors, stats = verify_ledger(repo_root, ledger_path, doc_path, sync_doc=args.sync_doc)

    if args.json:
        print(json.dumps({"ok": ok, "errors": errors, "stats": stats}, indent=2))
    else:
        if ok:
            mode = "SYNCED" if args.sync_doc else "VERIFIED"
            cap_c = stats["capability_counts"]
            print(
                f"{mode}: {stats['capabilities']} capabilities "
                f"(shipped={cap_c['shipped']}, partial={cap_c['partial']}, planned={cap_c['missing']}) · "
                f"CLI {stats['cli_count']}/{stats['cli_count']} · "
                f"MCP {stats['mcp_count']}/{stats['mcp_count']} · "
                f"XPC {stats['xpc_count']}/{stats['xpc_count']} · "
                f"Settings {stats['settings_tabs_count']}/{stats['settings_tabs_count']} · "
                f"cells(shipped={stats['status_counts']['shipped']}, "
                f"partial={stats['status_counts']['partial']}, "
                f"missing={stats['status_counts']['missing']}, "
                f"na={stats['status_counts']['na']})"
            )
        else:
            print(f"FAILED ({len(errors)} error(s)):", file=sys.stderr)
            for err in errors:
                print(f"  - {err}", file=sys.stderr)

    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())

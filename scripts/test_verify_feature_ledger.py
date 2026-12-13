#!/usr/bin/env python3
"""Unit tests for scripts/verify-feature-ledger.py covering positive pass and all negative/drift failure modes."""

from __future__ import annotations

import importlib.util
import json
import shutil
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
VERIFIER_PATH = REPO_ROOT / "scripts/verify-feature-ledger.py"

spec = importlib.util.spec_from_file_location("verify_feature_ledger", VERIFIER_PATH)
assert spec is not None and spec.loader is not None
vfl = importlib.util.module_from_spec(spec)
spec.loader.exec_module(vfl)


class FeatureLedgerVerifierTests(unittest.TestCase):
    def _clone_minimal_repo(self, tmpdir: Path) -> Path:
        """Copy only lightweight tracked text/plist files needed by verify_ledger into a temp repo."""
        dst = tmpdir / "repo"
        for rel in ("Package.swift", "README.md", "contracts", "docs", "Resources", "Sources", "Tests", ".github", "packaging", "site", "scripts", "tools"):
            src_path = REPO_ROOT / rel
            if src_path.is_dir():
                shutil.copytree(
                    src_path,
                    dst / rel,
                    ignore=shutil.ignore_patterns("__pycache__", "*.png", "*.jpg", "*.icns", "*.heic", "*.tiff", "*.webp", "*.avif", "*.ts", "*.wav"),
                )
            elif src_path.is_file():
                (dst / rel).parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(src_path, dst / rel)
        return dst

    def test_real_repo_passes_all_gates(self) -> None:
        ok, errors, stats = vfl.verify_ledger(
            REPO_ROOT,
            REPO_ROOT / "contracts/feature-ledger.json",
            REPO_ROOT / "docs/FEATURE_LEDGER.md",
            sync_doc=False,
        )
        self.assertTrue(ok, f"Expected pass, got errors: {errors}")
        self.assertEqual(stats["capabilities"], 51)
        self.assertEqual(stats["capability_counts"], {"shipped": 48, "partial": 2, "missing": 1})
        self.assertEqual(stats["cli_count"], 11)
        self.assertEqual(stats["mcp_count"], 7)
        self.assertEqual(stats["xpc_count"], 9)
        self.assertEqual(stats["settings_tabs_count"], 6)
        self.assertEqual(stats["legacy_guard"]["forbidden_hits"], 0)

    def test_fails_on_missing_symbol_anchor(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = self._clone_minimal_repo(Path(td))
            lp = repo / "contracts/feature-ledger.json"
            data = json.loads(lp.read_text(encoding="utf-8"))
            data["capabilities"][0]["surfaces"]["spotlight_panel"]["evidence"][0]["symbol"] = "NonExistentSymbolXYZ"
            lp.write_text(json.dumps(data, indent=2), encoding="utf-8")
            ok, errors, _ = vfl.verify_ledger(repo, lp, repo / "docs/FEATURE_LEDGER.md")
            self.assertFalse(ok)
            self.assertTrue(any("NonExistentSymbolXYZ" in e for e in errors), errors)

    def test_fails_on_missing_test_anchor(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = self._clone_minimal_repo(Path(td))
            lp = repo / "contracts/feature-ledger.json"
            data = json.loads(lp.read_text(encoding="utf-8"))
            data["capabilities"][0]["tests"][0]["symbol"] = "MissingTestAnchorXYZ"
            lp.write_text(json.dumps(data, indent=2), encoding="utf-8")
            ok, errors, _ = vfl.verify_ledger(repo, lp, repo / "docs/FEATURE_LEDGER.md")
            self.assertFalse(ok)
            self.assertTrue(any("MissingTestAnchorXYZ" in e for e in errors), errors)

    def test_fails_on_unregistered_cli_subcommand(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = self._clone_minimal_repo(Path(td))
            cli_main = repo / "Sources/PerglassesCLI/main.swift"
            text = cli_main.read_text(encoding="utf-8")
            cli_main.write_text(text.replace('case "mcp":', 'case "undocumented-cmd": break\n    case "mcp":'), encoding="utf-8")
            ok, errors, _ = vfl.verify_ledger(repo, repo / "contracts/feature-ledger.json", repo / "docs/FEATURE_LEDGER.md")
            self.assertFalse(ok)
            self.assertTrue(any("CLI subcommand drift" in e and "undocumented-cmd" in e for e in errors), errors)

    def test_fails_on_unregistered_mcp_tool(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = self._clone_minimal_repo(Path(td))
            mcp = repo / "Sources/PerglassesCLI/MCP/MCPServer.swift"
            text = mcp.read_text(encoding="utf-8")
            mcp.write_text(text.replace('"name": "ui_act",', '"name": "ui_act",\n            "name": "rogue_tool",'), encoding="utf-8")
            ok, errors, _ = vfl.verify_ledger(repo, repo / "contracts/feature-ledger.json", repo / "docs/FEATURE_LEDGER.md")
            self.assertFalse(ok)
            self.assertTrue(any("MCP tool drift" in e and "rogue_tool" in e for e in errors), errors)

    def test_fails_on_unregistered_xpc_operation(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = self._clone_minimal_repo(Path(td))
            broker = repo / "Sources/PerglassesControlBroker/AXBroker.swift"
            text = broker.read_text(encoding="utf-8")
            broker.write_text(
                text.replace('case "os_overview": operation = .osOverview', 'case "rogue_op": operation = .osOverview\n        case "os_overview": operation = .osOverview'),
                encoding="utf-8",
            )
            ok, errors, _ = vfl.verify_ledger(repo, repo / "contracts/feature-ledger.json", repo / "docs/FEATURE_LEDGER.md")
            self.assertFalse(ok)
            self.assertTrue(any("XPC operation drift" in e and "rogue_op" in e for e in errors), errors)

    def test_fails_on_unregistered_settings_tab(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = self._clone_minimal_repo(Path(td))
            settings = repo / "Sources/PerglassesApp/Settings/SettingsWindow.swift"
            text = settings.read_text(encoding="utf-8")
            settings.write_text(
                text.replace(
                    "case general, workflows, indexing, permissions, aiStorage, about",
                    "case general, workflows, indexing, permissions, aiStorage, about, rogueTab",
                ),
                encoding="utf-8",
            )
            ok, errors, _ = vfl.verify_ledger(repo, repo / "contracts/feature-ledger.json", repo / "docs/FEATURE_LEDGER.md")
            self.assertFalse(ok)
            self.assertTrue(any("Settings tab drift" in e and "rogueTab" in e for e in errors), errors)

    def test_fails_on_missing_waiver_or_tracking_task(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = self._clone_minimal_repo(Path(td))
            lp = repo / "contracts/feature-ledger.json"
            data = json.loads(lp.read_text(encoding="utf-8"))
            for cap in data["capabilities"]:
                if cap["id"] == "FEAT-DIST-02":
                    cap["surfaces"]["packaging_dist"]["tracking_task"] = ""
                    break
            lp.write_text(json.dumps(data, indent=2), encoding="utf-8")
            ok, errors, _ = vfl.verify_ledger(repo, lp, repo / "docs/FEATURE_LEDGER.md")
            self.assertFalse(ok)
            self.assertTrue(any("requires non-empty tracking_task" in e for e in errors), errors)

    def test_fails_on_forbidden_legacy_token_and_allowlist_overflow(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = self._clone_minimal_repo(Path(td))
            # Inject forbidden token
            (repo / "Sources/PerglassesCore/Metadata/Leak.swift").write_text("// legacy digup leak\n", encoding="utf-8")
            ok, errors, _ = vfl.verify_ledger(repo, repo / "contracts/feature-ledger.json", repo / "docs/FEATURE_LEDGER.md")
            self.assertFalse(ok)
            self.assertTrue(any("Forbidden legacy token" in e for e in errors), errors)
            (repo / "Sources/PerglassesCore/Metadata/Leak.swift").unlink()

            # Inject unallowlisted conditional token
            (repo / "Sources/PerglassesCore/Metadata/SaltusLeak.swift").write_text("// stray saltus\n", encoding="utf-8")
            ok2, errors2, _ = vfl.verify_ledger(repo, repo / "contracts/feature-ledger.json", repo / "docs/FEATURE_LEDGER.md")
            self.assertFalse(ok2)
            self.assertTrue(any("Unallowlisted legacy token" in e for e in errors2), errors2)
            (repo / "Sources/PerglassesCore/Metadata/SaltusLeak.swift").unlink()

            # Overflow allowlisted max_matches in AppPaths.swift
            app_paths = repo / "Sources/PerglassesCore/Platform/AppPaths.swift"
            app_paths.write_text(app_paths.read_text(encoding="utf-8") + "\n// extra saltus overflow\n", encoding="utf-8")
            ok3, errors3, _ = vfl.verify_ledger(repo, repo / "contracts/feature-ledger.json", repo / "docs/FEATURE_LEDGER.md")
            self.assertFalse(ok3)
            self.assertTrue(any("max_matches=" in e for e in errors3), errors3)

    def test_never_reads_dotenv_files(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = self._clone_minimal_repo(Path(td))
            (repo / ".env").write_text("SECRET_DIGUP_SALTUS=should_never_be_read\n", encoding="utf-8")
            ok, errors, _ = vfl.verify_ledger(repo, repo / "contracts/feature-ledger.json", repo / "docs/FEATURE_LEDGER.md")
            self.assertTrue(ok, f"Verifier should never read .env files, got errors: {errors}")

    def test_fails_on_stale_generated_markdown(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = self._clone_minimal_repo(Path(td))
            doc = repo / "docs/FEATURE_LEDGER.md"
            doc.write_text("# Stale doc\n", encoding="utf-8")
            ok, errors, _ = vfl.verify_ledger(repo, repo / "contracts/feature-ledger.json", doc)
            self.assertFalse(ok)
            self.assertTrue(any("Generated doc drift" in e for e in errors), errors)

    def test_fails_on_missing_cell_with_evidence(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = self._clone_minimal_repo(Path(td))
            lp = repo / "contracts/feature-ledger.json"
            data = json.loads(lp.read_text(encoding="utf-8"))
            mutated = False
            for cap in data["capabilities"]:
                for surface in cap["surfaces"].values():
                    if surface.get("status") == "missing":
                        surface["evidence"] = [
                            {"file": "Sources/PerglassesCore/Search/Searcher.swift", "symbol": "Searcher"}
                        ]
                        mutated = True
                        break
                if mutated:
                    break
            if not mutated:
                # Fallback if all capabilities are shipped: synthesize a missing cell with evidence.
                data["capabilities"][0]["surfaces"]["spotlight_panel"] = {
                    "status": "missing",
                    "evidence": [{"file": "Sources/PerglassesCore/Search/Searcher.swift", "symbol": "Searcher"}],
                    "waiver_reason": "Synthetic test waiver.",
                    "tracking_task": "TEST-MISSING",
                }
            lp.write_text(json.dumps(data, indent=2), encoding="utf-8")
            ok, errors, _ = vfl.verify_ledger(repo, lp, repo / "docs/FEATURE_LEDGER.md")
            self.assertFalse(ok)
            self.assertTrue(any("status 'missing' must have empty evidence" in e for e in errors), errors)


if __name__ == "__main__":
    unittest.main()

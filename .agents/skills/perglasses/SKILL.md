---
name: perglasses
description: >-
  Native Apple Silicon macOS Saltus / Perglasses workflow covering the 8-target
  acyclic Swift 6 architecture, static llama.cpp Metal build, XPC broker,
  Sparkle DMG/cask release, and remote-only E2E checks. Load before editing
  Sources/, Package.swift, or build/release scripts in perglasses/main.
---

# Saltus / Perglasses (`perglasses`)

Native Apple Silicon macOS desktop launcher, semantic search, and XPC control broker (**Saltus / Perglasses**, bundle ID `com.lixiaolai.saltus.macOS`, MIT fork of DigUp) using an 8-target acyclic Swift 6 architecture.

## 1. Repo Layout & Worktree Rule

- **Worktree hub:** Top directory is NOT a git repo; `main/` and `dev-docs/` are independent repos. Create linked worktrees with `./scripts/new-worktree.sh <name>` from the hub root (never nest worktrees). Keep `.env` at the workspace root outside both repos.
- **8-target acyclic Swift 6 layout (`Package.swift`):**
  - Level 0 leaves: `CLlama` (static `llama.cpp` Metal), `PerglassesCore` (SQLite/FTS5/Float16 vectors), `PerglassesControl` (OS-Control policy, denylist, XPC protocol, metadata-only audit log).
  - Level 1 libraries: `PerglassesRuntime` (EmbeddingGemma 2 via `CLlama`), `PerglassesLauncher` (sub-15 ms app catalog, frecency, calculator, conceal-safe clipboard, snippets).
  - Level 2 executables: `PerglassesCLI` (`perglasses` CLI + 7-tool Swift MCP server), `PerglassesControlBroker` (`perglasses-control` least-privilege XPC Accessibility broker depending ONLY on `PerglassesControl`), `PerglassesApp` (`Contents/MacOS/Perglasses`, Liquid Glass menubar/hotkey/search window + Sparkle 2.10.0).

## 2. Build, Test & Release Commands

```bash
# 1. Build static llama.cpp Metal dependency (first-time or Vendor update)
bash scripts/build-llama.sh

# 2. Swift unit tests (headless)
swift test

# 3. Signed app bundle in build.noindex/Perglasses.app (Hardened Runtime)
bash scripts/build.sh

# 4. Feature-ledger & i18n parity checks
python3 scripts/verify-feature-ledger.py
python3 scripts/verify-i18n.py

# 5. DMG release, Sparkle appcast & Homebrew cask rendering
bash scripts/release-macos-dmg.sh
python3 scripts/render-appcast.py
node scripts/render-homebrew-cask.mjs

# 6. Remote-only GUI/XPC E2E (NEVER run on the active workstation!)
bash scripts/run-remote-e2e.sh
bash scripts/test-xpc-e2e.sh
```

## 3. Hard-Won Scars & Domain Invariants

- **Guarded window/Settings frame persistence:** Reject degenerate `1x1` Settings window frames on save and self-heal invalid persisted frames on restore.
- **Quick Access UX invariants:** Preserve Quick Access drag positioning, keep expanded results visible, and remember the last query/position cleanly.
- **TCC Guided Permissions & CLI rigor:** Keep UX-013 Guided Permissions & Drag-Helper intact; reject unknown CLI flags strictly and honor subcommand `--help`.
- **Security & XPC least-privilege:** Keep `PerglassesControlBroker` depending strictly on `PerglassesControl` with metadata-only audit logs, denylist enforcement, and conceal-safe clipboard handling.
- **Product separation & MIT provenance:** Preserve upstream MIT copyright and `THIRD_PARTY` notices; keep `com.lixiaolai.saltus.macOS` settings, index, and Sparkle feeds isolated so upstream DigUp feeds never hijack Saltus.

## 4. Boundaries & Remote-GUI Rule

- **NEVER launch GUI automation, install dev builds into `/Applications`, or run E2E on the active Mac.** Offload all rendered UI, TCC, and XPC E2E checks to `ssh:apple_gui`.
- Never commit `.env`, `.sign-id`, private host aliases, or personal paths; **never `git push` without owner approval**.

## 5. References

- `AGENTS.md`, `README.md`, `Package.swift`, `docs/`

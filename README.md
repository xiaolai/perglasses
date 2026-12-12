# Perglasses

**[perglasses.com](https://perglasses.com)** · **[Releases](https://github.com/xiaolai/perglasses/releases)** — Native Apple Silicon macOS application combining on-device semantic file & code search, multi-hop Deep Search (XAG), a sub-15 ms Spotlight/Alfred launcher replacement, and a human-authorized, code-signed OS-Control XPC broker with a unified 7-tool Swift MCP server.

Local indexing, search, and launching run strictly on-device with zero analytics or telemetry. Optional multi-hop XAG Deep Search uses your configured planner with offline single-hop fallback.

## Install

Download the signed macOS DMG from [GitHub Releases](https://github.com/xiaolai/perglasses/releases/latest) or build from source:

```bash
git clone https://github.com/xiaolai/perglasses.git
cd perglasses
```

## Repository Layout

```text
Sources/                    # 8-target acyclic Swift 6 architecture
├── CLlama/                 # Static llama.cpp (Metal) C module map
├── PerglassesCore/         # Storage (SQLite/FTS5/Float16 vectors), Indexing, Extraction, Search, Model, Platform
├── PerglassesControl/      # OS-Control policy, denylist, XPC protocol, metadata-only audit log
├── PerglassesRuntime/      # EmbeddingGemma 2 runtime on static llama.cpp (Metal)
├── PerglassesLauncher/     # Sub-15 ms app catalog, frecency, calculator, conceal-safe clipboard, snippets
├── PerglassesCLI/          # `perglasses` CLI, indexing/search helper, and 7-tool Swift MCP server (`Helpers/perglasses mcp`)
├── PerglassesControlBroker/# `perglasses-control` least-privilege XPC Accessibility broker (depends only on PerglassesControl)
└── PerglassesApp/          # macOS 27 Liquid Glass menubar + hotkey + main search window UI (`Contents/MacOS/Perglasses`)

Tests/                      # 4 modular Swift test targets (Core, Launcher, Control, Runtime)
Resources/                  # Info.plist, entitlements, AppIcon/, LaunchAgents/
scripts/                    # Build, signing, DMG release, QA & E2E verification, patches/, testbed/
contracts/                  # Machine-checked feature ledger (feature-ledger.json)
docs/                       # Generated Feature Ledger and documentation
packaging/                  # Homebrew Cask packaging
site/                       # Static perglasses.com landing page & Sparkle appcast.xml
tools/                      # Development evaluation suites (evals/) and reference worker (worker/)
```

## Build & Test

Requirements: Apple Silicon Mac, Xcode / macOS SDK, CMake (`brew install cmake`).

```bash
# Build static llama.cpp with Metal (cached in Vendor/llama/) and run all 4 test suites
scripts/build-llama.sh
swift test

# Build signed release bundle (build.noindex/Perglasses.app)
scripts/build.sh
```

## License

MIT License. See [LICENSE](LICENSE) and [Resources/Acknowledgements.txt](Resources/Acknowledgements.txt).

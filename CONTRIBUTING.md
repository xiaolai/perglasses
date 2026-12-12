# Contributing to Perglasses

## Requirements

- Apple Silicon Mac with Xcode installed
- `cmake` (`brew install cmake`) for building static `llama.cpp` with Metal

## First Build

```bash
scripts/build-llama.sh
swift test
scripts/build.sh
```

- `scripts/build-llama.sh` builds static `llama.cpp` into `Vendor/llama/` (rebuilt only when its tag or patch changes).
- `swift test` runs all 4 modular test suites (`PerglassesCoreTests`, `PerglassesLauncherTests`, `PerglassesControlTests`, `PerglassesRuntimeTests`).
- `scripts/build.sh` produces `build.noindex/Perglasses.app` containing `Contents/MacOS/Perglasses`, `Contents/Helpers/perglasses`, `Contents/Helpers/perglasses-control`, and `Contents/Library/LaunchAgents/com.perglasses.app.control.plist`.

## Architecture Boundaries

1. **`PerglassesControlBroker` is least-privilege:** it must depend ONLY on `PerglassesControl` (never `PerglassesCore`, `PerglassesRuntime`, or `PerglassesApp`).
2. **Never break live index compatibility:** keep `LlamaEmbedder.modelInfo`, `LlamaEmbedder.vectorVersion`, and `IndexOptions.fingerprint` stable so existing indexes never require re-indexing.
3. **Design tokens:** keep all UI layout/spacing/opacity constants in `Sources/PerglassesApp/DesignSystem/PerglassesTokens.swift`.

## Development Runs

```bash
scripts/dev-run.sh
```

`scripts/dev-run.sh` builds and runs `build.noindex/Perglasses.app` against an isolated `.dev/` index and testbed (`~/PerglassesTestbed`) so development runs never touch your live index or settings.

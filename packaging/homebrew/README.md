# Perglasses Homebrew Cask Packaging

This directory contains the Homebrew Cask definition for **Perglasses** (`packaging/homebrew/Casks/perglasses.rb`).

## Install (once tap/release is published)

```bash
brew install --cask perglasses/tap/perglasses
```

This installs `/Applications/Perglasses.app` and links the `perglasses` CLI helper into Homebrew's `bin/`.

## Release Update Flow

1. Build and notarize the release DMG:
   ```bash
   NOTARY_PROFILE="<profile>" scripts/release-macos-dmg.sh --version 0.2.0 --notarize
   ```
2. Render the updated Cask formula with the release SHA-256:
   ```bash
   node scripts/render-homebrew-cask.mjs \
     --version 0.2.0 \
     --sha256 "$(awk '{print $1}' dist/Perglasses-0.2.0-macos-arm64.dmg.sha256)" \
     --out packaging/homebrew/Casks/perglasses.rb
   ```
3. Lint before publishing:
   ```bash
   brew style packaging/homebrew/Casks/perglasses.rb
   ```

#!/usr/bin/env node
import test from "node:test";
import assert from "node:assert/strict";
import { renderPerglassesCask } from "./render-homebrew-cask.mjs";

test("renderPerglassesCask produces valid Homebrew Cask with version, sha256, binary, and uninstall", () => {
  const sha = "a".repeat(64);
  const out = renderPerglassesCask({ version: "0.2.0", sha256: sha });
  assert.match(out, /cask "perglasses" do/);
  assert.match(out, /version "0\.2\.0"/);
  assert.match(out, new RegExp(`sha256 "${sha}"`));
  assert.match(out, /depends_on macos: :sonoma/);
  assert.match(out, /binary "#\{appdir\}\/Perglasses\.app\/Contents\/Helpers\/perglasses"/);
  assert.match(out, /launchctl: "com\.perglasses\.app\.control"/);
  assert.match(out, /quit:\s+"com\.perglasses\.app\.macOS"/);
});

test("renderPerglassesCask rejects invalid version or sha256", () => {
  assert.throws(() => renderPerglassesCask({ version: "bad", sha256: "a".repeat(64) }));
  assert.throws(() => renderPerglassesCask({ version: "0.2.0", sha256: "short" }));
});

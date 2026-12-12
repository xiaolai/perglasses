#!/usr/bin/env node
import fs from "node:fs";
import path from "node:path";

export function renderPerglassesCask({ version, sha256, repo = "xiaolai/perglasses", arch = "arm64" }) {
  if (!version || !/^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?$/.test(version)) {
    throw new Error(`Invalid semver version: ${version}`);
  }
  if (!sha256 || !/^[0-9a-f]{64}$/i.test(sha256)) {
    throw new Error(`Invalid 64-hex sha256: ${sha256}`);
  }
  const cleanSha = sha256.toLowerCase();
  return `# frozen_string_literal: true

cask "perglasses" do
  version "${version}"
  sha256 "${cleanSha}"

  url "https://github.com/${repo}/releases/download/v#{version}/Perglasses-#{version}-macos-${arch}.dmg",
      verified: "github.com/${repo}/"
  name "Perglasses"
  desc "Local-first multimodal search, Spotlight launcher, and safe MCP control"
  homepage "https://perglasses.com/"

  depends_on macos: :sonoma

  app "Perglasses.app"
  binary "#{appdir}/Perglasses.app/Contents/Helpers/perglasses"

  uninstall launchctl: "com.perglasses.app.control",
            quit:      "com.perglasses.app.macOS"

  zap trash: [
    "~/Library/Application Support/Perglasses",
    "~/Library/Caches/com.perglasses.app.macOS",
    "~/Library/Preferences/com.perglasses.app.macOS.plist",
  ]
end
`;
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const args = process.argv.slice(2);
  let version = "";
  let sha256 = "";
  let repo = "xiaolai/perglasses";
  let arch = "arm64";
  let outPath = "";
  for (let i = 0; i < args.length; i += 1) {
    const a = args[i];
    if (a === "--version") version = args[++i] || "";
    else if (a === "--sha256") sha256 = args[++i] || "";
    else if (a === "--repo") repo = args[++i] || repo;
    else if (a === "--arch") arch = args[++i] || arch;
    else if (a === "--out") outPath = args[++i] || "";
  }
  const rendered = renderPerglassesCask({ version, sha256, repo, arch });
  if (outPath) {
    fs.mkdirSync(path.dirname(outPath), { recursive: true });
    fs.writeFileSync(outPath, rendered, "utf8");
  } else {
    process.stdout.write(rendered);
  }
}

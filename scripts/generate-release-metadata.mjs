#!/usr/bin/env node
// Generate Sparkle appcast.xml, SHA256SUMS.txt, and Homebrew Cask formula for a release DMG.
import { createHash } from "node:crypto";
import { mkdirSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { basename, join, resolve } from "node:path";

const args = process.argv.slice(2);
const opts = {};
for (let i = 0; i < args.length; i += 1) {
  const key = args[i];
  if (!key.startsWith("--")) throw new Error(`Unexpected argument: ${key}`);
  opts[key.slice(2)] = args[++i];
}

const required = ["dmg", "version", "build", "out-dir"];
for (const key of required) {
  if (!opts[key]) throw new Error(`Missing required option --${key}`);
}

const repo = opts.repo ?? "adam-narozniak/local-tts-with-highlighting-for-ai-agents";
const minOS = opts["min-os"] ?? "15.0";
const dmgPath = resolve(opts.dmg);
const dmgName = basename(dmgPath);
const outDir = resolve(opts["out-dir"]);
const edSignature = opts["ed-signature"] ?? "";
const pubDate = opts["pub-date"] ?? new Date().toUTCString();

const dmgBytes = readFileSync(dmgPath);
const sha256 = createHash("sha256").update(dmgBytes).digest("hex");
const length = statSync(dmgPath).size;

const releasePage = `https://github.com/${repo}/releases/tag/v${opts.version}`;
const downloadURL = `https://github.com/${repo}/releases/download/v${opts.version}/${dmgName}`;

function escapeXML(text) {
  return String(text)
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&apos;");
}

mkdirSync(outDir, { recursive: true });
mkdirSync(join(outDir, "Casks"), { recursive: true });

writeFileSync(join(outDir, "SHA256SUMS.txt"), `${sha256}  ${dmgName}\n`);

if (edSignature) {
  const appcast = `<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>Local TTS for AI Agents</title>
    <link>https://github.com/${escapeXML(repo)}</link>
    <description>Signed macOS updates for Local TTS with Highlighting for AI Agents.</description>
    <language>en</language>
    <item>
      <title>Version ${escapeXML(opts.version)}</title>
      <pubDate>${escapeXML(pubDate)}</pubDate>
      <sparkle:version>${escapeXML(opts.build)}</sparkle:version>
      <sparkle:shortVersionString>${escapeXML(opts.version)}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>${escapeXML(minOS)}</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>${escapeXML(releasePage)}</sparkle:fullReleaseNotesLink>
      <description><![CDATA[<p>Local TTS ${escapeXML(opts.version)} for Apple silicon Macs (macOS ${escapeXML(minOS)}+). See the <a href="${escapeXML(releasePage)}">GitHub release notes</a> for full details.</p>]]></description>
      <enclosure url="${escapeXML(downloadURL)}" length="${length}" type="application/octet-stream" sparkle:edSignature="${escapeXML(edSignature)}" />
    </item>
  </channel>
</rss>
`;
  writeFileSync(join(outDir, "appcast.xml"), appcast);
}

const cask = `cask "local-tts" do
  version "${opts.version}"
  sha256 "${sha256}"

  url "https://github.com/${repo}/releases/download/v#{version}/Local-TTS-#{version}-arm64.dmg"
  name "Local TTS"
  desc "Offline text-to-speech with synchronized word highlighting for AI agent apps"
  homepage "https://github.com/${repo}"

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: ">= :sequoia"

  app "Local TTS.app"

  zap trash: [
    "~/Library/Caches/com.usefulfirst.local-tts-macos",
    "~/Library/HTTPStorages/com.usefulfirst.local-tts-macos",
    "~/Library/Preferences/com.usefulfirst.local-tts-macos.plist",
  ]
end
`;

writeFileSync(join(outDir, "Casks/local-tts.rb"), cask);
console.log(JSON.stringify({ dmgName, sha256, length, hasAppcast: Boolean(edSignature), outDir }, null, 2));

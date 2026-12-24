#!/usr/bin/env node
// Verify pinned notice/dependency hashes and assemble release legal files.
import { createHash } from "node:crypto";
import { copyFileSync, existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const manifest = JSON.parse(readFileSync(join(root, "Kokoro/licenses/manifest.json"), "utf8"));

function sha256(path) {
  return createHash("sha256").update(readFileSync(path)).digest("hex");
}

function assertEqual(actual, expected, label) {
  if (actual !== expected) {
    throw new Error(`${label} mismatch: expected ${expected}, found ${actual}`);
  }
}

function verifyManifest() {
  for (const [relativePath, entry] of Object.entries(manifest.files)) {
    const full = join(root, relativePath);
    if (!existsSync(full)) {
      throw new Error(`Missing retained legal or model file: ${relativePath}`);
    }
    assertEqual(sha256(full), entry.sha256, `SHA-256 for ${relativePath}`);
  }

  const lock = JSON.parse(readFileSync(join(root, "Kokoro/package-lock.json"), "utf8"));
  for (const pkg of ["onnxruntime-node", "phonemizer", "kokoro-js"]) {
    const actual = lock.packages?.[`node_modules/${pkg}`]?.version;
    assertEqual(actual, manifest.components[pkg].version, `Kokoro/package-lock.json ${pkg} version`);
  }

  const model = JSON.parse(readFileSync(join(root, "Kokoro/model.json"), "utf8"));
  assertEqual(model.source, manifest.components["kokoro-model"].source, "Kokoro/model.json source");
  assertEqual(model.revision, manifest.components["kokoro-model"].revision, "Kokoro/model.json revision");

  const kokoroBuild = readFileSync(join(root, "Kokoro/build.sh"), "utf8");
  const nodeMatch = kokoroBuild.match(/nodeDist=node-v([0-9.]+)-darwin-arm64/);
  assertEqual(nodeMatch?.[1], manifest.components.node.version, "Kokoro/build.sh Node.js version");

  const resolvedPath = join(root, "Package.resolved");
  if (existsSync(resolvedPath)) {
    const resolved = JSON.parse(readFileSync(resolvedPath, "utf8"));
    const sparkle = resolved.pins?.find((pin) => pin.identity === "sparkle");
    assertEqual(sparkle?.state?.version, manifest.components.sparkle.version, "Package.resolved Sparkle version");
  }
}

function renderSourceTxt(version) {
  const repo = "https://github.com/adam-narozniak/local-tts-with-highlighting-for-ai-agents";
  const c = manifest.components;
  return [
    "Local TTS with Highlighting for AI Agents — dependency origin and source information",
    "",
    "Original software and Local TTS V2-A word aligner weights (Kokoro/word-aligner.onnx)",
    "are copyright 2026 Adam Narożniak and licensed under GPL-3.0-or-later.",
    "See COPYRIGHT.txt and LICENSE.txt.",
    "",
    `App version ${version} — source and build instructions`,
    `${repo}/archive/refs/tags/v${version}.zip`,
    "",
    "Project repository",
    repo,
    "",
    "Kokoro model, English voice packs, tokenizer and adapted pronunciation rules",
    `  https://huggingface.co/${c["kokoro-model"].source}/tree/${c["kokoro-model"].revision}`,
    `  ${c["kokoro-js"].source}`,
    "  Apache-2.0 (KOKORO-LICENSE). The build patches excitation noise, phase and",
    "  inverse-transform scaling and exposes model durations and prosody for alignment.",
    `  The local frontend adapts kokoro-js ${c["kokoro-js"].version}'s normalization and pronunciation.`,
    "",
    `Node.js ${c.node.version} for Apple silicon, including runtime dependencies`,
    `  ${c.node.source}`,
    "  NODE-LICENSE",
    "",
    `Microsoft ONNX Runtime ${c["onnxruntime-node"].version} (native Node binding and common API)`,
    `  ${c["onnxruntime-node"].source}`,
    "  onnxruntime-LICENSE.txt and onnxruntime-ThirdPartyNotices.txt",
    "  The upstream notice compilation also covers other platforms and optional code.",
    "",
    `Sparkle ${c.sparkle.version} (macOS software update framework)`,
    `  ${c.sparkle.source}`,
    "  SPARKLE-LICENSE.txt",
    "",
    `The embedded eSpeak engine and data are supplied by the published phonemizer`,
    `${c.phonemizer.version} package from xenova/phonemizer.js. Local TTS bundles that package`,
    "without maintaining a separate native engine fork.",
    "Publisher source:",
    `  ${c.phonemizer.source}`,
    "Published package:",
    `  ${c.phonemizer.packageUrl}`,
    "",
    "The source references below are inferred from the investigation recorded in",
    "docs/espeak-provenance.md (and Local TTS with Highlighting). We reproduced all",
    "333 data files. After changing the candidate binding's phoneme mode from 8194",
    "to 130, we also matched all 40 English test cases. The publisher has not",
    "confirmed the native revision, all patches or the original build settings.",
    "These comparisons cannot establish that the listed sources include every change",
    "in the supplied engine.",
    "",
    "eSpeak NG source candidate:",
    "  https://github.com/espeak-ng/espeak-ng/tree/b774a8fd712e2b43510c1cb6c2b8cd3f22fe0a86",
    "Emscripten 3.1.30 source reference:",
    "  https://github.com/emscripten-core/emscripten/tree/cfe2bdfe2692457cb5f5770672f6e5ccb3ffc2f2",
    "",
    "See THIRD-PARTY-NOTICES.txt for retained third-party licenses and credits.",
    ""
  ].join("\n");
}

function section(title, scope, body) {
  const rule = "=".repeat(title.length);
  return `${title}\n${rule}\n${scope ? `\n${scope}\n` : ""}\n${body.trim()}\n`;
}

function renderThirdPartyNotices(resourcesDir) {
  const kokoroLicenses = join(resourcesDir, "Kokoro/licenses");
  const readRequired = (path) => {
    if (!existsSync(path)) {
      throw new Error(`Missing license file needed for THIRD-PARTY-NOTICES.txt: ${path}`);
    }
    return readFileSync(path, "utf8");
  };

  const parts = [
    [
      "Local TTS with Highlighting for AI Agents — Third-Party Licenses and Notices",
      "",
      "Original project code, documentation and Local TTS V2-A word aligner weights",
      "are licensed under GPL-3.0-or-later (see LICENSE.txt and COPYRIGHT.txt).",
      "Third-party software, models, voices and runtime libraries bundled with this",
      "application retain their respective copyright and license terms below.",
      "Where an upstream notice set includes optional or multi-platform components,",
      "its inclusion preserves upstream attribution and does not impose additional",
      "restrictions on the application as a whole."
    ].join("\n"),
    section(
      `Sparkle ${manifest.components.sparkle.version}`,
      `Source: ${manifest.components.sparkle.source}`,
      readRequired(join(root, "Resources/licenses/SPARKLE-LICENSE.txt"))
    ),
    section(
      `Kokoro-82M v1.0 ONNX Model & kokoro-js ${manifest.components["kokoro-js"].version}`,
      `Model: https://huggingface.co/${manifest.components["kokoro-model"].source}/tree/${manifest.components["kokoro-model"].revision}\n` +
        `Package: ${manifest.components["kokoro-js"].source}\n` +
        "Build-time graph edits patch excitation noise, phase and inverse-transform scaling and expose durations and prosody for word alignment.",
      readRequired(join(kokoroLicenses, "KOKORO-LICENSE"))
    ),
    section(
      `Node.js ${manifest.components.node.version} (Apple silicon standalone runtime)`,
      `Source: ${manifest.components.node.source}`,
      readRequired(join(kokoroLicenses, "NODE-LICENSE"))
    ),
    section(
      `Microsoft ONNX Runtime ${manifest.components["onnxruntime-node"].version}`,
      `Source: ${manifest.components["onnxruntime-node"].source}`,
      readRequired(join(root, "Kokoro/licenses/onnxruntime-LICENSE.txt")) +
        "\n\n---\n\n" +
        readRequired(join(root, "Kokoro/licenses/onnxruntime-ThirdPartyNotices.txt"))
    ),
    section(
      `phonemizer ${manifest.components.phonemizer.version} (JavaScript wrapper)`,
      `Source: ${manifest.components.phonemizer.source}\nPackage: ${manifest.components.phonemizer.packageUrl}\nWrapper license does not replace the embedded eSpeak NG GPL-3.0-or-later terms below.`,
      readRequired(join(kokoroLicenses, "PHONEMIZER-LICENSE"))
    ),
    section(
      "eSpeak NG embedded in phonemizer",
      "GPL-3.0-or-later engine and data supplied by phonemizer 1.2.1. Inferred source candidate and evidence limits are documented in SOURCE.txt and docs/espeak-provenance.md.",
      readRequired(join(root, "Kokoro/licenses/espeak-ng-ATTRIBUTION.txt")) +
        "\n\n---\n\n" +
        readRequired(join(root, "Kokoro/licenses/espeak-ng-COPYING.txt")) +
        "\n\n---\n\n" +
        readRequired(join(root, "Kokoro/licenses/unicode-COPYING.txt"))
    ),
    section(
      "Emscripten, musl and LLVM supporting runtime notices",
      "Retained runtime notices for Emscripten 3.1.30 (eSpeak NG) and supporting C/C++ runtime libraries, including optional portions.",
      [
        "emscripten-LICENSE.txt",
        "musl-COPYRIGHT.txt",
        "llvm-compiler-rt-LICENSE.txt",
        "llvm-libcxx-LICENSE.txt",
        "llvm-libcxxabi-LICENSE.txt",
        "llvm-libunwind-LICENSE.txt",
        "llvm-libc-LICENSE.txt",
        "runtime-source-NOTICES.txt"
      ]
        .map((file) => `--- ${file} ---\n\n${readRequired(join(root, "Kokoro/licenses", file)).trim()}`)
        .join("\n\n")
    )
  ];

  return parts.join("\n\n") + "\n";
}

const args = process.argv.slice(2);
let outDir = null;
let version = "0.1.0";
for (let i = 0; i < args.length; i += 1) {
  if (args[i] === "--out") outDir = args[++i];
  else if (args[i] === "--version") version = args[++i];
  else if (args[i] === "--check") continue;
  else throw new Error(`Unknown argument: ${args[i]}`);
}

verifyManifest();

if (outDir) {
  const resourcesDir = resolve(outDir);
  const kokoroLicenses = join(resourcesDir, "Kokoro/licenses");
  mkdirSync(kokoroLicenses, { recursive: true });
  copyFileSync(
    join(root, "Resources/licenses/SPARKLE-LICENSE.txt"),
    join(kokoroLicenses, "SPARKLE-LICENSE.txt")
  );
  writeFileSync(join(kokoroLicenses, "SOURCE.txt"), renderSourceTxt(version));
  writeFileSync(join(resourcesDir, "THIRD-PARTY-NOTICES.txt"), renderThirdPartyNotices(resourcesDir));
}

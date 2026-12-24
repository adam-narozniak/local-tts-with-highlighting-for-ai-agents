#!/usr/bin/env node
// Audit a built Local TTS.app bundle before notarizing or publishing.
import { execFileSync, spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { extname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const root = resolve(fileURLToPath(new URL("..", import.meta.url)));
const manifest = JSON.parse(readFileSync(join(root, "Kokoro/licenses/manifest.json"), "utf8"));
const modelManifest = JSON.parse(readFileSync(join(root, "Kokoro/model.json"), "utf8"));

const args = process.argv.slice(2);
let appPath = join(root, "dist/Local TTS.app");
let requireUpdaterKey = false;
let requireHardened = false;

for (let i = 0; i < args.length; i += 1) {
  if (args[i] === "--app") appPath = resolve(args[++i]);
  else if (args[i] === "--require-updater-key") requireUpdaterKey = true;
  else if (args[i] === "--require-hardened") requireHardened = true;
  else throw new Error(`Unknown argument: ${args[i]}`);
}

const failures = [];
function check(condition, message) {
  if (!condition) failures.push(message);
}

function sha256(path) {
  return createHash("sha256").update(readFileSync(path)).digest("hex");
}

function plistValue(plistPath, key) {
  try {
    return execFileSync("/usr/bin/plutil", ["-extract", key, "raw", "-o", "-", plistPath], {
      encoding: "utf8",
      stdio: ["ignore", "pipe", "ignore"]
    }).trim();
  } catch {
    return null;
  }
}

check(existsSync(appPath), `App bundle missing at ${appPath}`);
const contents = join(appPath, "Contents");
const resources = join(contents, "Resources");
const plistPath = join(contents, "Info.plist");
const mainBinary = join(contents, "MacOS/LocalTTS");

check(existsSync(plistPath), "Contents/Info.plist is missing");
check(existsSync(mainBinary), "Contents/MacOS/LocalTTS is missing");
check(existsSync(join(contents, "Frameworks/Sparkle.framework/Versions/B/Sparkle")), "Sparkle.framework is missing");

const bundleId = plistValue(plistPath, "CFBundleIdentifier");
const version = plistValue(plistPath, "CFBundleShortVersionString");
const build = plistValue(plistPath, "CFBundleVersion");
const minOS = plistValue(plistPath, "LSMinimumSystemVersion");
const uiElement = plistValue(plistPath, "LSUIElement");
const feedURL = plistValue(plistPath, "SUFeedURL");
const publicKey = plistValue(plistPath, "SUPublicEDKey") ?? "";
const profiling = plistValue(plistPath, "SUEnableSystemProfiling");

check(bundleId === "com.usefulfirst.local-tts-macos", `Unexpected CFBundleIdentifier: ${bundleId}`);
check(Boolean(version && /^\d+\.\d+\.\d+([-.+][0-9A-Za-z.-]+)?$/.test(version)), `Invalid CFBundleShortVersionString: ${version}`);
check(Boolean(build && /^\d+$/.test(build)), `Invalid CFBundleVersion: ${build}`);
check(minOS === "15.0", `Unexpected LSMinimumSystemVersion: ${minOS}`);
check(uiElement === "true", `LSUIElement must be true, found: ${uiElement}`);
check(Boolean(feedURL && feedURL.startsWith("https://")), `SUFeedURL must be HTTPS, found: ${feedURL}`);
check(profiling === "false", `SUEnableSystemProfiling must be false, found: ${profiling}`);

if (requireUpdaterKey) {
  const decoded = Buffer.from(publicKey, "base64");
  check(
    publicKey.length > 0 && decoded.length === 32 && decoded.toString("base64") === publicKey,
    "SUPublicEDKey must be a valid 32-byte base64 Ed25519 public key"
  );
}

const requiredFiles = [
  "LICENSE.txt",
  "COPYRIGHT.txt",
  "THIRD-PARTY-NOTICES.txt",
  "LocalTTS.icns",
  "Kokoro/node",
  "Kokoro/synthesize.cjs",
  "Kokoro/runtime/helper.cjs",
  "Kokoro/model.onnx",
  "Kokoro/tokenizer.json",
  "Kokoro/voices.json",
  "Kokoro/word-aligner.onnx",
  "Kokoro/bin/napi-v6/darwin/arm64/libonnxruntime.1.dylib",
  "Kokoro/bin/napi-v6/darwin/arm64/onnxruntime_binding.node",
  "Kokoro/licenses/SOURCE.txt",
  "Kokoro/licenses/NODE-LICENSE",
  "Kokoro/licenses/KOKORO-LICENSE",
  "Kokoro/licenses/PHONEMIZER-LICENSE",
  "Kokoro/licenses/SPARKLE-LICENSE.txt"
];

for (const rel of requiredFiles) {
  check(existsSync(join(resources, rel)), `Missing bundled resource: Contents/Resources/${rel}`);
}

const alignerPath = join(resources, "Kokoro/word-aligner.onnx");
if (existsSync(alignerPath)) {
  check(
    sha256(alignerPath) === manifest.files["Kokoro/word-aligner.onnx"].sha256,
    "Bundled Kokoro/word-aligner.onnx SHA-256 does not match manifest"
  );
}

for (const voice of modelManifest.voices) {
  check(
    existsSync(join(resources, "Kokoro/voices", `${voice.id}.bin`)),
    `Missing bundled voice file: voices/${voice.id}.bin`
  );
}

const sourceTxtPath = join(resources, "Kokoro/licenses/SOURCE.txt");
if (existsSync(sourceTxtPath) && version) {
  const sourceTxt = readFileSync(sourceTxtPath, "utf8");
  check(
    sourceTxt.includes(`/archive/refs/tags/v${version}.zip`),
    `SOURCE.txt does not reference release tag v${version}`
  );
  check(
    !sourceTxt.includes("Complete source availability for distribution has not been established"),
    "SOURCE.txt still contains pre-release draft disclaimer"
  );
}

// Verify rpaths on main executable contain @executable_path/../Frameworks and no host paths.
if (existsSync(mainBinary)) {
  const otool = execFileSync("/usr/bin/otool", ["-l", mainBinary], { encoding: "utf8" });
  const rpaths = [];
  const lines = otool.split("\n");
  for (let i = 0; i < lines.length; i += 1) {
    if (lines[i].includes("cmd LC_RPATH") && lines[i + 2]) {
      const match = lines[i + 2].match(/path\s+(\S+)/);
      if (match) rpaths.push(match[1]);
    }
  }
  check(
    rpaths.includes("@executable_path/../Frameworks"),
    `LocalTTS binary missing @executable_path/../Frameworks rpath (found: ${rpaths.join(", ")})`
  );
  for (const rpath of rpaths) {
    check(!rpath.startsWith("/Users/"), `LocalTTS binary contains developer path rpath: ${rpath}`);
  }
}

// Scan bundled text assets for forbidden files or leaked host paths.
const forbiddenNames = new Set([".DS_Store", ".signing-identity", ".env", "AuthKey"]);
const textExts = new Set([".txt", ".json", ".plist", ".cjs", ".mjs", ".js"]);
const homeUser = process.env.USER;
const hostPathPattern = homeUser ? new RegExp(`/Users/${homeUser.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}(?:/|["'\\s]|$)`) : null;

function walk(dir) {
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const full = join(dir, entry.name);
    if (forbiddenNames.has(entry.name) || entry.name.endsWith(".p8") || entry.name.endsWith(".p12")) {
      failures.push(`Forbidden file inside app bundle: ${full.slice(appPath.length + 1)}`);
      continue;
    }
    if (entry.isSymbolicLink()) continue;
    if (entry.isDirectory()) {
      walk(full);
      continue;
    }
    if (hostPathPattern && textExts.has(extname(entry.name))) {
      const size = statSync(full).size;
      if (size <= 5 * 1024 * 1024) {
        const content = readFileSync(full, "utf8");
        if (hostPathPattern.test(content)) {
          failures.push(`Developer home path found in ${full.slice(appPath.length + 1)}`);
        }
      }
    }
  }
}
walk(appPath);

// Verify code signatures and Hardened Runtime flags.
try {
  execFileSync("/usr/bin/codesign", ["--verify", "--deep", "--strict", appPath], { stdio: "pipe" });
} catch (error) {
  failures.push(`codesign --verify --deep --strict failed: ${error.stderr?.toString() ?? error.message}`);
}

if (requireHardened) {
  const binaries = [
    mainBinary,
    join(resources, "Kokoro/node"),
    join(resources, "Kokoro/bin/napi-v6/darwin/arm64/libonnxruntime.1.dylib"),
    join(resources, "Kokoro/bin/napi-v6/darwin/arm64/onnxruntime_binding.node"),
    join(contents, "Frameworks/Sparkle.framework")
  ];
  for (const bin of binaries) {
    const result = spawnSync("/usr/bin/codesign", ["-dv", bin], { encoding: "utf8" });
    const combined = `${result.stdout ?? ""}\n${result.stderr ?? ""}`;
    check(
      result.status === 0 && /flags=0x[0-9a-f]+\([^)]*runtime[^)]*\)/i.test(combined),
      `Hardened Runtime not enabled on ${bin.slice(appPath.length + 1)}`
    );
  }
}

if (failures.length > 0) {
  console.error("Release audit failed:");
  for (const failure of failures) console.error(`  - ${failure}`);
  process.exit(1);
}

console.log(`Release audit passed for Local TTS ${version} (${build}) at ${appPath}`);

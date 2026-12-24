import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import manifest from "./model.json" with { type: "json" };
import { prepareKokoroModel } from "./speech/kokoro-model.mjs";

const destination = process.argv[2];
const cache = ".cache";
function verifiedBytes(path, file) {
  if (!existsSync(path)) return null;
  const bytes = readFileSync(path);
  return file.size === bytes.length && createHash("sha256").update(bytes).digest("hex") === file.sha256 ? bytes : null;
}

function acquire(file) {
  const path = join(cache, file.path);
  // The kokoro-js tarball includes copies of the published English voices.
  const shipped = join("node_modules/kokoro-js", file.path);
  const local = verifiedBytes(path, file) ?? verifiedBytes(shipped, file);
  if (local) return local;
  const temp = path + "." + process.pid;
  mkdirSync(dirname(path), { recursive: true });
  const url = "https://huggingface.co/" + manifest.source + "/resolve/" + manifest.revision + "/" + file.path;
  console.error("Downloading " + file.path);
  execFileSync("/usr/bin/curl", ["-fsSL", "--proto", "=https", "--retry", "3", "-o", temp, url]);
  const bytes = verifiedBytes(temp, file);
  if (!bytes) throw new Error("Checksum failed: " + file.path);
  renameSync(temp, path);
  return bytes;
}

mkdirSync(join(destination, "voices"), { recursive: true });
for (const file of manifest.files) {
  const bytes = acquire(file);
  if (file.path === "onnx/model.onnx") {
    writeFileSync(join(destination, "model.onnx"), prepareKokoroModel(bytes));
  } else {
    writeFileSync(join(destination, file.path), bytes);
  }
}
writeFileSync(join(destination, "voices.json"), JSON.stringify(manifest.voices));

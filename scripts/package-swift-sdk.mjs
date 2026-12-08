import { cpSync, mkdtempSync, rmSync, mkdirSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";
const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const staging = mkdtempSync(join(tmpdir(), "fastcat-swift-package-"));
try {
  const name = "fastcat_support_swift";
  mkdirSync(join(staging, name));
  for (const entry of [
    "Package.swift",
    "README.md",
    "Sources",
    "Tests",
    "Examples",
  ]) {
    cpSync(join(root, "sdk", name, entry), join(staging, name, entry), {
      recursive: true,
    });
  }
  const output = join(root, "public", "fastcat_support_swift_sdk.zip");
  rmSync(output, { force: true });
  execFileSync("zip", ["-qr", output, name], { cwd: staging });
  console.log("Swift SDK 已打包：public/fastcat_support_swift_sdk.zip");
} finally {
  rmSync(staging, { recursive: true, force: true });
}

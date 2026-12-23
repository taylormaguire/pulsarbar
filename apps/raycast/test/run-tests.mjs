import { build } from "esbuild";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "pulsarbar-raycast-test-"));
const outFile = path.join(tmpDir, "raycast.test.cjs");

try {
  await build({
    entryPoints: [path.resolve("test/raycast.test.ts")],
    outfile: outFile,
    bundle: true,
    platform: "node",
    format: "cjs",
    target: "node22",
    external: ["node:*"],
  });
  const res = spawnSync(process.execPath, ["--test", outFile], { stdio: "inherit" });
  process.exitCode = res.status ?? 1;
} finally {
  fs.rmSync(tmpDir, { recursive: true, force: true });
}

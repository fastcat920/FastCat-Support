import { spawn } from "node:child_process";
import { once } from "node:events";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { createServer } from "node:net";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const directory = mkdtempSync(join(tmpdir(), "fastcat-swift-contract-"));
const listener = createServer();
await new Promise((resolve) => listener.listen(0, "127.0.0.1", resolve));
const port = listener.address().port;
await new Promise((resolve) => listener.close(resolve));
const backend = spawn(process.execPath, ["server.mjs"], {
  cwd: root,
  env: {
    ...process.env,
    HOST: "127.0.0.1",
    PORT: String(port),
    DB_PATH: join(directory, "test.db"),
    BACKUP_DIR: join(directory, "backups"),
  },
  stdio: ["ignore", "pipe", "pipe"],
});
let logs = "";
backend.stdout.on("data", (data) => {
  logs += data;
});
backend.stderr.on("data", (data) => {
  logs += data;
});
try {
  const base = `http://127.0.0.1:${port}`;
  let ready = false;
  for (let i = 0; i < 100; i++) {
    if (backend.exitCode !== null)
      throw Error(`Temporary backend failed: ${logs}`);
    try {
      if ((await fetch(base + "/api/setup")).ok) {
        ready = true;
        break;
      }
    } catch {}
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  if (!ready) throw Error(`Temporary backend did not start: ${logs}`);
  const setup = await fetch(base + "/api/setup", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      name: "Swift Test",
      email: "swift@local.test",
      password: "swift-integration-test-password",
    }),
  });
  if (!setup.ok) throw Error("Temporary workspace setup failed");
  const swift = spawn(
    "swift",
    ["test", "--package-path", join(root, "sdk", "fastcat_support_swift")],
    {
      cwd: root,
      env: { ...process.env, FASTCAT_SWIFT_TEST_URL: base },
      stdio: "inherit",
    },
  );
  swift.on("error", (error) => console.error(error.message));
  const [code] = await once(swift, "exit");
  if (code !== 0) process.exitCode = code || 1;
} finally {
  if (backend.exitCode === null) {
    const exited = once(backend, "exit");
    backend.kill("SIGTERM");
    const timer = setTimeout(() => backend.kill("SIGKILL"), 5000);
    await exited;
    clearTimeout(timer);
  }
  rmSync(directory, { recursive: true, force: true });
}

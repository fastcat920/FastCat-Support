import { test } from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { once } from "node:events";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
test("GitHub source HTTP endpoints require admin session and never return saved credentials", async () => {
  const dir = mkdtempSync(join(tmpdir(), "fc-github-api-"));
  const processServer = spawn(process.execPath, ["server.mjs"], {
    env: {
      ...process.env,
      PORT: "14695",
      DB_PATH: join(dir, "test.db"),
      BACKUP_DIR: join(dir, "backups"),
    },
    stdio: ["ignore", "pipe", "pipe"],
  });
  let cookie = "";
  const call = async (path, method = "GET", body) => {
    const response = await fetch("http://127.0.0.1:14695/api" + path, {
      method,
      headers: { "Content-Type": "application/json", Cookie: cookie },
      body: body ? JSON.stringify(body) : undefined,
    });
    return { response, body: await response.json() };
  };
  try {
    await Promise.race([
      once(processServer.stdout, "data"),
      once(processServer, "exit").then(() => {
        throw Error("server failed");
      }),
    ]);
    assert.equal((await call("/knowledge/github")).response.status, 401);
    const setup = await call("/setup", "POST", {
      name: "Admin",
      email: "github@local.test",
      password: "github-api-test-password",
    });
    cookie = setup.response.headers.get("set-cookie").split(";")[0];
    const input = {
      name: "Source",
      repository: "https://github.com/example/repository",
      ref: "main",
      includes: ["src"],
      collectionId: "default",
      token: "private-read-token",
    };
    const created = await call("/knowledge/github", "POST", input);
    assert.equal(created.response.status, 201);
    assert.equal(created.body.hasCredential, true);
    assert.ok(!JSON.stringify(created.body).includes("private-read-token"));
    const sources = await call("/knowledge/github");
    assert.equal(sources.body.length, 1);
    assert.equal(sources.body[0].secret, undefined);
    const update = await call(
      "/knowledge/github/" + created.body.id + "/credential",
      "POST",
      { token: "new-private-token" },
    );
    assert.equal(update.response.status, 200);
    assert.ok(!JSON.stringify(update.body).includes("new-private-token"));
    assert.equal(
      (
        await call("/knowledge/github", "POST", {
          ...input,
          includes: ["../secrets"],
        })
      ).response.status,
      400,
    );
    assert.equal(
      (
        await call("/knowledge/github/" + created.body.id + "/sync", "POST", {
          previewId: "nonexistent",
        })
      ).response.status,
      409,
    );
    assert.equal(
      (await call("/knowledge/github/" + created.body.id, "DELETE")).response
        .status,
      200,
    );
    assert.equal((await call("/knowledge/github")).body.length, 0);
  } finally {
    const stopped = once(processServer, "exit");
    processServer.kill("SIGTERM");
    await stopped;
    rmSync(dir, { recursive: true, force: true });
  }
});

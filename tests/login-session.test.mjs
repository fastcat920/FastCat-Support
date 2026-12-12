import { test } from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { once } from "node:events";
import { DatabaseSync } from "node:sqlite";

test("remembered login uses matching sliding 15-day cookie and database expiry; default stays 24h and logout revokes", async () => {
  const dir = mkdtempSync(join(tmpdir(), "fc-login-"));
  const child = spawn(process.execPath, ["server.mjs"], {
    env: {
      ...process.env,
      PORT: "14691",
      DB_PATH: join(dir, "test.db"),
      BACKUP_DIR: join(dir, "backups"),
    },
    stdio: ["ignore", "pipe", "pipe"],
  });
  let db;
  async function call(path, body, cookie) {
    return fetch("http://127.0.0.1:14691/api" + path, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        ...(cookie ? { Cookie: cookie } : {}),
      },
      body: JSON.stringify(body),
    });
  }
  try {
    await Promise.race([
      once(child.stdout, "data"),
      once(child, "exit").then(() => {
        throw Error("server failed");
      }),
    ]);
    const credentials = {
      email: "login@local.test",
      password: "long-test-password",
    };
    assert.equal(
      (await call("/setup", { ...credentials, name: "Admin" })).status,
      200,
    );
    db = new DatabaseSync(join(dir, "test.db"));
    for (const [rememberMe, seconds] of [
      [false, 86400],
      [true, 1296000],
      ["true", 86400],
    ]) {
      const before = Date.now();
      const res = await call("/login", { ...credentials, rememberMe });
      assert.equal(res.status, 200);
      const cookie = res.headers.get("set-cookie");
      assert.ok(cookie.includes("Max-Age=" + seconds));
      assert.ok(cookie.includes("HttpOnly"));
      assert.ok(cookie.includes("SameSite=Strict"));
      const token = cookie.match(/^fc_session=([^;]+)/)[1];
      const row = db
        .prepare("SELECT expires FROM sessions WHERE token=?")
        .get(token);
      assert.ok(
        row.expires >= before + seconds * 1000 &&
          row.expires <= Date.now() + seconds * 1000,
      );
      const headers = { Cookie: cookie.split(";")[0] };
      const nearExpiry = Date.now() + 120000;
      db.prepare("UPDATE sessions SET expires=? WHERE token=?").run(nearExpiry, token);
      const me = () => fetch("http://127.0.0.1:14691/api/me", { headers });
      assert.equal((await me()).headers.get("set-cookie"), null);
      headers["X-FC-Active"] = "1";
      const active = await me();
      assert.equal(active.status, 200);
      const updated = db.prepare("SELECT expires FROM sessions WHERE token=?").get(token);
      if (rememberMe === true) {
        assert.match(active.headers.get("set-cookie"), /Max-Age=1296000/);
        assert.ok(updated.expires >= before + seconds * 1000);
        assert.equal((await me()).headers.get("set-cookie"), null);
        db.prepare("UPDATE sessions SET expires=0 WHERE token=?").run(token);
        assert.equal((await me()).status, 401);
        db.prepare("UPDATE sessions SET expires=? WHERE token=?").run(nearExpiry, token);
      } else {
        assert.equal(active.headers.get("set-cookie"), null);
        assert.equal(updated.expires, nearExpiry);
      }
      const logout = await call("/logout", {}, cookie.split(";")[0]);
      assert.equal(logout.status, 200);
      assert.equal(
        db.prepare("SELECT token FROM sessions WHERE token=?").get(token),
        undefined,
      );
    }
  } finally {
    db?.close();
    const stopped = once(child, "exit");
    child.kill("SIGTERM");
    await stopped;
    rmSync(dir, { recursive: true, force: true });
  }
});

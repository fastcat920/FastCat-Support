import { test } from "node:test";
import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { createHash } from "node:crypto";
import { mkdtempSync, rmSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import {
  migrateFeatures,
  indexKnowledge,
  searchKnowledge,
} from "../lib/features.mjs";
import {
  createGithubKnowledge,
  githubRepository,
  githubPaths,
  allowedGithubFile,
} from "../lib/github-knowledge.mjs";
const sha = (text) =>
  createHash("sha1")
    .update(`blob ${Buffer.byteLength(text)}\0`)
    .update(text)
    .digest("hex");
function setup() {
  const dir = mkdtempSync(join(tmpdir(), "fc-github-")),
    db = new DatabaseSync(":memory:");
  db.exec(
    "PRAGMA foreign_keys=ON; CREATE TABLE resources(id TEXT PRIMARY KEY,kind TEXT,name TEXT,description TEXT,config TEXT,created TEXT)",
  );
  migrateFeatures(db);
  let files = {
      "src/app.ts":
        'export function reconnect() { return "reconnect network"; }',
    },
    truncated = false,
    broken = false,
    blobCalls = 0;
  const calls = [];
  const fetcher = async (url, opts) => {
    calls.push({ url, opts });
    assert.ok(url.startsWith("https://api.github.com/repos/owner/repo/"));
    assert.equal(opts.redirect, "error");
    if (url.includes("/commits/"))
      return Response.json({
        sha: "a".repeat(40),
        commit: { tree: { sha: "b".repeat(40) } },
      });
    if (url.includes("/git/trees/"))
      return Response.json({
        truncated,
        tree: Object.entries(files).map(([path, text]) => ({
          path,
          size: Buffer.byteLength(text),
          sha: sha(text),
          type: "blob",
          mode: "100644",
        })),
      });
    blobCalls++;
    if (broken) return new Response("", { status: 500 });
    const text = Object.values(files).find((text) => url.endsWith(sha(text)));
    return Response.json({
      encoding: "base64",
      content: Buffer.from(text).toString("base64"),
    });
  };
  const providers = {
    async *complete() {
      yield "功能：重新连接\n入口：待核对\n参考 src/app.ts:1";
    },
  };
  const github = createGithubKnowledge({
    db,
    keyPath: join(dir, "key"),
    indexKnowledge,
    fetcher,
    providers,
  });
  async function call(path = "", method = "GET", data = {}, role = "admin") {
    let result;
    await github.handle({
      req: { method },
      res: {},
      url: new URL("http://local/api/knowledge/github" + path),
      u: { id: "admin", role },
      body: async () => data,
      send: (_r, status, body) => {
        result = { status, body };
      },
    });
    return result;
  }
  async function source() {
    return (
      await call("", "POST", {
        name: "Client",
        repository: "https://github.com/owner/repo",
        ref: "main",
        includes: ["src"],
        excludes: [],
        collectionId: "default",
        platform: "iOS",
        version: "1",
        token: "private-token",
      })
    ).body;
  }
  async function sync(id) {
    const p = (await call("/" + id + "/preview", "POST")).body;
    await call("/" + id + "/sync", "POST", { previewId: p.id });
    for (let i = 0; i < 100; i++) {
      if (
        db
          .prepare("SELECT status FROM github_knowledge_sources WHERE id=?")
          .get(id).status !== "running"
      )
        return p;
      await new Promise((r) => setTimeout(r, 1));
    }
    throw Error("sync stuck");
  }
  return {
    db,
    call,
    source,
    sync,
    calls,
    get blobs() {
      return blobCalls;
    },
    set files(v) {
      files = v;
    },
    set truncated(v) {
      truncated = v;
    },
    set broken(v) {
      broken = v;
    },
    close() {
      db.close();
      rmSync(dir, { recursive: true, force: true });
    },
  };
}
test("GitHub paths reject non-GitHub targets, traversal, secrets, dependencies and path prefix collisions", () => {
  assert.equal(
    githubRepository("https://github.com/owner/repo.git"),
    "owner/repo",
  );
  for (const value of [
    "http://github.com/o/r",
    "https://github.com.evil/o/r",
    "https://user:token@github.com/o/r",
    "https://github.com/o/r/tree/main",
    "https://github.com/o/r?token=x",
  ])
    assert.throws(() => githubRepository(value));
  for (const value of [
    "../src",
    "/src",
    "src/../secret",
    "src/%2e%2e",
    "src/*",
    "src\\x",
  ])
    assert.throws(() => githubPaths([value]));
  assert.ok(allowedGithubFile("src/login.ts", ["src"]));
  assert.equal(allowedGithubFile("src2/login.ts", ["src"]), false);
  for (const path of [
    "src/.env",
    "src/node_modules/a.js",
    "src/private-key.json",
    "src/firebase-adminsdk.json",
    "src/a.png",
    "src/secret.ts",
    "src/exclude/a.ts",
  ])
    assert.equal(allowedGithubFile(path, ["src"], ["src/exclude"]), false);
});
test("preview is metadata-only, tokens are encrypted/never returned, drafts are not searchable until approval; incremental sync and deletion require review", async () => {
  const f = setup();
  try {
    const s = await f.source();
    assert.equal(s.secret, undefined);
    assert.equal(s.hasCredential, true);
    assert.ok(!JSON.stringify(s).includes("private-token"));
    assert.ok(
      !f.db
        .prepare("SELECT secret FROM github_knowledge_sources")
        .get()
        .secret.includes("private-token"),
    );
    await assert.rejects(f.call("", "GET", {}, "agent"), /管理员/);
    const p = (await f.call("/" + s.id + "/preview", "POST")).body;
    assert.equal(f.blobs, 0);
    assert.equal(p.files[0].change, "added");
    await f.sync(s.id);
    assert.equal(searchKnowledge(f.db, "reconnect").length, 0);
    let file = (await f.call("/" + s.id + "?path=src%2Fapp.ts")).body;
    assert.ok(file.url.includes("/blob/" + "a".repeat(40) + "/src/app.ts#L1"));
    const generated = await f.call("/" + s.id + "/generate", "POST", {
      path: "src/app.ts",
    });
    assert.ok(generated.body.draft.includes("重新连接"));
    assert.equal(searchKnowledge(f.db, "reconnect").length, 0);
    await f.call("/" + s.id + "/publish", "POST", {
      path: file.path,
      sha: file.sha,
      draft: "重新连接 reconnect 操作说明",
      includeCode: true,
    });
    assert.ok(searchKnowledge(f.db, "reconnect").length > 0);
    assert.equal(
      f.db.prepare("SELECT reviewed_by FROM github_knowledge_files").get()
        .reviewed_by,
      "admin",
    );
    assert.ok(
      f.db
        .prepare("SELECT content FROM knowledge_chunks")
        .all()
        .every((r) => r.content.includes("github.com/owner/repo/blob/")),
    );
    const count = f.blobs;
    await f.sync(s.id);
    assert.equal(f.blobs, count);
    assert.equal(
      f.db.prepare("SELECT status FROM github_knowledge_files").get().status,
      "published",
    );
    f.files = {
      "src/app.ts": 'export function reconnect() { return "new behavior"; }',
    };
    await f.sync(s.id);
    assert.equal(
      f.db.prepare("SELECT status FROM github_knowledge_files").get().status,
      "pending",
    );
    assert.ok(
      searchKnowledge(f.db, "reconnect").some((r) =>
        r.content.includes("操作说明"),
      ),
    );
    await assert.rejects(
      f.call("/" + s.id + "/publish", "POST", {
        path: file.path,
        sha: file.sha,
        draft: "stale",
      }),
      /更新/,
    );
    f.files = {};
    await f.sync(s.id);
    file = (await f.call("/" + s.id + "?path=src%2Fapp.ts")).body;
    assert.equal(file.status, "deleted");
    assert.ok(searchKnowledge(f.db, "reconnect").length > 0);
    await f.call("/" + s.id + "/publish", "POST", {
      path: file.path,
      sha: file.sha,
      draft: "确认删除",
    });
    assert.equal(searchKnowledge(f.db, "reconnect").length, 0);
    assert.ok(
      f.calls.every(
        (c) => c.opts.headers.Authorization === "Bearer private-token",
      ),
    );
  } finally {
    f.close();
  }
});
test("truncated trees and failed blob fetch cannot overwrite published knowledge", async () => {
  const f = setup();
  try {
    const s = await f.source();
    f.truncated = true;
    await assert.rejects(f.call("/" + s.id + "/preview", "POST"), /截断/);
    f.truncated = false;
    f.broken = true;
    await f.sync(s.id);
    assert.equal(
      f.db.prepare("SELECT status FROM github_knowledge_sources").get().status,
      "failed",
    );
    assert.equal(
      f.db.prepare("SELECT count(*) n FROM github_knowledge_files").get().n,
      0,
    );
  } finally {
    f.close();
  }
});

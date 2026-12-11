import { test } from "node:test";
import assert from "node:assert/strict";
import { createDirectMessages } from "../public/direct-messages.js";
const tick = () => new Promise((r) => setTimeout(r, 0));
test("local bubble appears before request resolves and persists until server echo", async () => {
  let resolve;
  const sending = new Promise((r) => (resolve = r));
  const snapshots = [];
  const direct = createDirectMessages({
    send: () => sending,
    onChange: (rows) => snapshots.push(rows.map((r) => ({ ...r }))),
  });
  const id = direct.enqueue({ conversationId: "a", body: "hello" });
  assert.equal(snapshots[0][0].body, "hello");
  assert.equal(direct.list()[0].state, "sending");
  resolve();
  await tick();
  assert.equal(direct.list()[0].state, "sent");
  direct.reconcile([{ client_id: id }], "other");
  assert.equal(direct.list().length, 1);
  direct.reconcile([{ client_id: id }], "a");
  assert.equal(direct.list().length, 0);
});
test("early echo before HTTP response never restores a duplicate bubble", async () => {
  let reject;
  const direct = createDirectMessages({
    send: () => new Promise((_r, j) => (reject = j)),
  });
  const id = direct.enqueue({ conversationId: "a", body: "hello" });
  direct.reconcile([{ client_id: id }], "a");
  reject(Error("response lost"));
  await tick();
  assert.equal(direct.list().length, 0);
});
test("failed text and images retry with same ID and do not auto resend", async () => {
  const ids = [];
  let fail = true;
  const direct = createDirectMessages({
    send: async (r) => {
      ids.push(r.id);
      if (fail) throw Error("offline");
    },
  });
  const file = new Blob(["image"], { type: "image/png" });
  const id = direct.enqueue({ conversationId: "a", file, filename: "a.png" });
  await tick();
  assert.equal(direct.list()[0].state, "failed");
  assert.equal(direct.list()[0].file, file);
  assert.equal(ids.length, 1);
  fail = false;
  await direct.retry(id);
  assert.deepEqual(ids, [id, id]);
  assert.equal(direct.list()[0].state, "sent");
  await direct.retry(id);
  assert.equal(ids.length, 2);
});
test("identity changes block retries and close discards local state", async () => {
  let allowed = true;
  const direct = createDirectMessages({
    send: async () => {
      throw Error("offline");
    },
    canSend: () => allowed,
  });
  const id = direct.enqueue({ conversationId: "a", body: "private" });
  await tick();
  allowed = false;
  await direct.retry(id);
  assert.throws(() => direct.enqueue({ body: "no" }));
  direct.close();
  assert.equal(direct.list().length, 0);
});

test("persisted image restores as retryable, keeps ID, and legacy queue never sends it twice", async () => {
  const { indexedDB } = await import("fake-indexeddb");
  globalThis.indexedDB = indexedDB;
  Object.defineProperty(globalThis, "navigator", {
    value: { onLine: true },
    configurable: true,
  });
  globalThis.window = new EventTarget();
  const { createDirectPersistence, createOutbox } =
    await import("../public/outbox.js");
  const persistence = createDirectPersistence("staff:persist-test");
  const first = createDirectMessages({
    persistence,
    send: () => new Promise(() => {}),
  });
  await first.ready;
  const id = first.enqueue({
    conversationId: "chat",
    file: new Blob(["image"], { type: "image/png" }),
    filename: "photo.png",
  });
  for (let n = 0; n < 100 && !(await persistence.load()).length; n++)
    await tick();
  first.close();
  const sent = [];
  const restored = createDirectMessages({
    persistence,
    send: async (r) => sent.push(r.id),
  });
  await restored.ready;
  assert.equal(restored.list()[0].id, id);
  assert.equal(restored.list()[0].state, "failed");
  assert.equal(restored.list()[0].file.size, 5);
  assert.equal(sent.length, 0);
  const legacy = createOutbox({
    owner: "staff:persist-test",
    send: async () => {
      throw Error("must not duplicate");
    },
  });
  assert.equal((await legacy.list()).length, 0);
  assert.equal((await createDirectPersistence("staff:other").load()).length, 0);
  await restored.retry(id);
  assert.deepEqual(sent, [id]);
  assert.equal((await persistence.load())[0].state, "sent");
  restored.reconcile([{ client_id: id }], "chat");
  for (let n = 0; n < 100 && (await persistence.load()).length; n++)
    await tick();
  assert.equal((await persistence.load()).length, 0);
  restored.close();
  legacy.close();
});

test("discard only removes failed local messages", async () => {
  const d = createDirectMessages({
    send: async () => {
      throw Error("offline");
    },
  });
  const id = d.enqueue({ conversationId: "a", body: "failed" });
  d.discard(id);
  assert.equal(d.list().length, 1);
  await tick();
  d.discard(id);
  assert.equal(d.list().length, 0);
});

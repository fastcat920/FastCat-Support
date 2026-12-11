import { test } from "node:test";
import assert from "node:assert/strict";
import { parseFragment } from "parse5";
import { createGithubKnowledgeUI } from "../public/github-knowledge.js";
const E = (v) =>
  String(v ?? "").replace(
    /[&<>"']/g,
    (c) =>
      ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[
        c
      ],
  );
function harness(sources = []) {
  const dialogs = [],
    calls = [],
    errors = [];
  const source = {
    id: "source",
    collection_id: "default",
    name: "Client",
    repository: "owner/repo",
    ref: "main",
    includes: ["src"],
    platform: "iOS",
    version: "1",
    status: "idle",
  };
  const file = {
    path: "src/View.swift",
    content: 'Text("Hello")',
    draft: "待审核",
    sha: "abc",
    commit_id: "def",
    url: "https://github.com/owner/repo/blob/def/src/View.swift#L1",
    lines: 1,
    status: "pending",
  };
  const api = async (path, opts = {}) => {
    const body = opts.body ? JSON.parse(opts.body) : undefined;
    calls.push({ path, body, method: opts.method });
    if (path === "/knowledge/github" && !opts.method) return sources;
    if (path.endsWith("/files")) return [file];
    if (path.includes("?path=")) return file;
    if (path.endsWith("/generate")) return { draft: "功能说明" };
    return { id: "new" };
  };
  function modal(title, html, label, submit) {
    const elements = [];
    const stack = [parseFragment(html)];
    while (stack.length) {
      const node = stack.pop();
      if (node.tagName) {
        const attrs = Object.fromEntries(
          (node.attrs || []).map((a) => [a.name, a.value]),
        );
        elements.push({
          attrs,
          dataset: Object.fromEntries(
            Object.entries(attrs)
              .filter(([k]) => k.startsWith("data-"))
              .map(([k, v]) => [
                k.slice(5).replace(/-([a-z])/g, (_, c) => c.toUpperCase()),
                v,
              ]),
          ),
          disabled: false,
          value: "",
        });
      }
      stack.push(...(node.childNodes || []));
    }
    const match = (e, q) =>
      q.startsWith("#")
        ? e.attrs.id === q.slice(1)
        : /^\[([^=\]]+)(?:="([^"]*)")?\]$/.test(q) &&
          (() => {
            const m = q.match(/^\[([^=\]]+)(?:="([^"]*)")?\]$/);
            return (
              m[1] in e.attrs && (m[2] === undefined || e.attrs[m[1]] === m[2])
            );
          })();
    const result = {
      title,
      html,
      label,
      submit,
      remove() {},
      querySelector: (q) => elements.find((e) => match(e, q)),
      querySelectorAll: (q) => elements.filter((e) => match(e, q)),
    };
    dialogs.push(result);
    return result;
  }
  return {
    ui: createGithubKnowledgeUI({
      api,
      E,
      modal,
      toast: (e) => errors.push(e),
    }),
    dialogs,
    calls,
    errors,
    source,
    file,
  };
}
test("GitHub source UI submits project modal plain-object fields and path arrays", async () => {
  const h = harness();
  await h.ui.open("default");
  h.dialogs[0].querySelector("#github-add").onclick();
  const add = h.dialogs.at(-1);
  await add.submit({
    name: "Client",
    repository: "https://github.com/owner/repo",
    ref: "main",
    includes: "src\n README.md\n",
    excludes: "src/tests",
    platform: "iOS",
    version: "1",
    token: "readonly",
  });
  const sent = h.calls.find((c) => c.method === "POST");
  assert.deepEqual(sent.body.includes, ["src", "README.md"]);
  assert.deepEqual(sent.body.excludes, ["src/tests"]);
  assert.equal(sent.body.collectionId, "default");
});
test("GitHub review UI can generate and approve summaries without FormData-only APIs", async () => {
  const h = harness();
  const sources = [h.source];
  const x = harness(sources);
  await x.ui.open("default");
  await x.dialogs[0].querySelector("[data-github-files]").onclick();
  await x.dialogs.at(-1).querySelector("[data-github-review]").onclick();
  const review = x.dialogs.at(-1);
  await review.querySelector("#github-generate").onclick();
  assert.equal(review.querySelector('[name="draft"]').value, "功能说明");
  await review.submit({ draft: "审核通过", includeCode: "on" });
  const sent = x.calls.find((c) => c.path.endsWith("/publish"));
  assert.equal(sent.body.draft, "审核通过");
  assert.equal(sent.body.includeCode, true);
  assert.equal(sent.body.sha, "abc");
});

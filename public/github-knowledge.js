export function createGithubKnowledgeUI({ api, E, modal, toast }) {
  const request = (path, body) =>
    api("/knowledge/github" + path, {
      method: "POST",
      body: JSON.stringify(body),
    });
  const run = (fn) => async () => {
    try {
      await fn();
    } catch (e) {
      toast(e.message);
    }
  };
  async function open(collectionId) {
    const sources = (await api("/knowledge/github")).filter(
      (s) => s.collection_id === collectionId,
    );
    const o = modal(
      "GitHub 代码来源",
      `<p class="notice">指定仓库内文件或目录，先预览，再同步到待审核区。未发布内容不参与客服检索；关联代码须显式加入路径。仅手动同步。</p><button type="button" id="github-add" class="primary">＋ 添加 GitHub 来源</button><button type="button" id="github-refresh">刷新状态</button>${sources.map((s) => `<section class="panel"><h3>${E(s.name)}</h3><p>${E(s.repository)} · ${E(s.ref)} · ${E(s.platform)} ${E(s.version)}</p><p class="small">路径：${E(s.includes.join("、"))} · 凭据：${s.hasCredential ? "已加密保存" : "公开仓库"} · 状态：${E({ idle: "待预览", running: "同步中", succeeded: "同步完成", failed: "同步失败" }[s.status] || s.status)}</p>${s.last_commit ? `<p class="small">最近同步 commit：${E(s.last_commit)}</p>` : ""}${s.error ? `<p class="error">${E(s.error)}</p>` : ""}<div class="row"><button data-github-preview="${s.id}" ${s.status === "running" ? "disabled" : ""}>预览变更并同步</button><button data-github-files="${s.id}">文件与待审核说明</button><button data-github-token="${s.id}">更新凭据</button><button data-github-remove="${s.id}" class="quiet danger">移除来源</button></div></section>`).join("") || "<p>当前知识库没有 GitHub 来源。</p>"}`,
      "关闭",
      async () => {},
    );
    o.querySelector("#github-refresh").onclick = run(async () => {
      o.remove();
      await open(collectionId);
    });
    o.querySelector("#github-add").onclick = () =>
      add(collectionId, async () => {
        o.remove();
        await open(collectionId);
      });
    for (const b of o.querySelectorAll("[data-github-preview]"))
      b.onclick = run(async () => {
        b.disabled = true;
        try {
          const p = await request(
            "/" + b.dataset.githubPreview + "/preview",
            {},
          );
          modal(
            "确认文件变更",
            `<p class="notice">本次读取固定 commit ${E(p.commit)}，不会执行仓库代码；同步后仍需审核发布。最多 60 文件，每文件 128 KiB，合计 1 MiB。</p><div style="max-height:55vh;overflow:auto"><table class="table"><thead><tr><th>文件</th><th>变更</th><th>字节</th></tr></thead><tbody>${p.files.map((f) => `<tr><td>${E(f.path)}</td><td>${E({ added: "新增", modified: "更新", unchanged: "未变更" }[f.change])}</td><td>${f.size}</td></tr>`).join("")}${p.deleted.map((path) => `<tr><td>${E(path)}</td><td>已移除（须审核撤下知识）</td><td>—</td></tr>`).join("")}</tbody></table></div>`,
            "确认同步到待审核区",
            async () => {
              await request("/" + b.dataset.githubPreview + "/sync", {
                previewId: p.id,
              });
              toast("同步已开始，请刷新状态查看结果");
              o.remove();
              await open(collectionId);
            },
          );
        } finally {
          b.disabled = false;
        }
      });
    for (const b of o.querySelectorAll("[data-github-files]"))
      b.onclick = run(() => files(b.dataset.githubFiles));
    for (const b of o.querySelectorAll("[data-github-token]"))
      b.onclick = () =>
        modal(
          "更新 GitHub 凭据",
          '<label>新的只读 Token<input type="password" name="token" autocomplete="new-password" required maxlength="4096"></label><p class="small">仅需所选仓库 Contents: Read。保存后不回显，旧凭据被替换。</p>',
          "保存",
          async (f) => {
            await request("/" + b.dataset.githubToken + "/credential", {
              ...f,
            });
            toast("凭据已更新");
          },
        );
    for (const b of o.querySelectorAll("[data-github-remove]"))
      b.onclick = () =>
        modal(
          "移除 GitHub 来源",
          "<p>将删除来源配置和待审核源码，已发布知识保留，可在知识库中另行删除。</p>",
          "确认移除",
          async () => {
            await api("/knowledge/github/" + b.dataset.githubRemove, {
              method: "DELETE",
            });
            o.remove();
            await open(collectionId);
          },
        );
  }
  function add(collectionId, refresh) {
    modal(
      "添加 GitHub 代码来源",
      `<label>来源名称<input name="name" required maxlength="150"></label><label>GitHub 仓库地址<input name="repository" type="url" placeholder="https://github.com/owner/repo" required></label><label>分支、标签或 commit<input name="ref" value="main" required maxlength="150"></label><label>包含路径（每行一个文件或目录，必填）<textarea name="includes" required placeholder="src/pages\nsrc/components\nREADME.md"></textarea></label><label>排除路径（每行一个，选填）<textarea name="excludes"></textarea></label><label>平台<input name="platform" placeholder="网页 / iOS / Android / macOS" maxlength="100"></label><label>适用版本<input name="version" placeholder="例如 3.6.2；分支代码不代表已发布" maxlength="100"></label><label>私有仓库只读 Token（公开仓库可留空）<input type="password" name="token" autocomplete="new-password" maxlength="4096"></label><p class="small">凭据加密保存且不回显。默认跳过隐藏文件、依赖、构建产物、锁文件及敏感凭据文件。文件源码存储于服务数据库，请仅导入客服可用资料。</p>`,
      "保存来源",
      async (f) => {
        const b = { ...f };
        b.includes = b.includes
          .split("\n")
          .map((s) => s.trim())
          .filter(Boolean);
        b.excludes = b.excludes
          .split("\n")
          .map((s) => s.trim())
          .filter(Boolean);
        await request("", { ...b, collectionId });
        await refresh();
      },
    );
  }
  async function files(id) {
    const rows = await api("/knowledge/github/" + id + "/files");
    const o = modal(
      "GitHub 文件与审核",
      `<p class="small">源码变化会生成新待审核版本，旧发布内容继续使用；删除文件须审核后撤下知识。</p><div style="max-height:60vh;overflow:auto">${rows.map((f) => `<section class="panel"><strong>${E(f.path)}</strong><p class="small">${E({ pending: "待审核", published: "已发布", deleted: "待审核删除", removed: "已撤下" }[f.status] || f.status)} · commit ${E(f.commit_id)}${f.published_sha && f.sha !== f.published_sha ? " · 已发布版本与当前源码不同" : ""}</p><button type="button" data-github-review="${E(f.path)}">查看源码与审核</button></section>`).join("") || "<p>暂无文件，请先预览并同步。</p>"}</div>`,
      "关闭",
      async () => {},
    );
    for (const b of o.querySelectorAll("[data-github-review]"))
      b.onclick = run(() => review(id, b.dataset.githubReview));
  }
  async function review(id, path) {
    const f = await api(
      "/knowledge/github/" + id + "?path=" + encodeURIComponent(path),
    );
    const o = modal(
      "审核功能说明",
      `<p>${E(path)}</p><p class="small">commit ${E(f.commit_id)} · ${f.lines} 行 · <a href="${E(f.url)}" target="_blank" rel="noopener">打开 GitHub 固定版本源码 ↗</a></p><details><summary>查看带行号源码</summary><pre style="max-height:30vh;overflow:auto">${E(
        f.content
          .split("\n")
          .map((l, i) => `${i + 1}: ${l}`)
          .join("\n"),
      )}</pre></details>${f.status === "deleted" ? '<p class="error">文件已从来源移除，确认后撤下其已发布知识。</p>' : '<button type="button" id="github-generate">根据源码生成说明草稿</button><p class="small">会将当前文件最多 500 行／30,000 字符发送给已配置的对话模型。关联文件未自动读取，资料不足须人工补充；生成会产生模型用量。</p>'}<label>审核后的功能说明<textarea name="draft" rows="12" required maxlength="20000">${E(f.draft)}</textarea></label>${f.status === "deleted" ? "" : '<label><input type="checkbox" name="includeCode">同时发布源码参考（含路径、commit 和行号；可被客服 AI 检索）</label>'}<p class="notice">发布前核对入口、步骤、平台和版本，删除凭据及内部机密。待确认内容不要当作已实现功能发布。</p>`,
      f.status === "deleted" ? "确认撤下知识" : "审核通过并发布",
      async (form) => {
        await request("/" + id + "/publish", {
          path,
          sha: f.sha,
          draft: form.draft,
          includeCode: form.includeCode === "on",
        });
        toast("审核结果已保存，已发布内容将供知识检索使用");
      },
    );
    const generate = o.querySelector("#github-generate");
    if (generate)
      generate.onclick = run(async () => {
        generate.disabled = true;
        try {
          const r = await request("/" + id + "/generate", { path });
          o.querySelector('[name="draft"]').value = r.draft;
          toast("草稿已生成，尚未发布");
        } finally {
          generate.disabled = false;
        }
      });
  }
  return { open };
}

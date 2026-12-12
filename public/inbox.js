document.addEventListener("load", (event) => {
  const image = event.target;
  if (image instanceof HTMLImageElement && image.classList.contains("visitor-photo"))
    image.classList.add("loaded");
}, true);
import { createDirectMessages } from "./direct-messages.js";
import { openAssistance } from "./assistance.js";
import { withMessageDays } from "./message-days.js";
import { receiptMarkup } from "./message-status.js";
import { nextConversation } from "./inbox-selection.js";
import { bindComposer } from "./chat-controls.js";
import { renderMessage, bindMessageActions } from "./message-renderer.js";
import {
  createOutbox,
  outboxHTML,
  bindOutbox,
  createDirectPersistence,
} from "./outbox.js";
import { createMediaUI } from "./media.js";
export function createInboxUI({
  api,
  E,
  modal,
  toast,
  getMe,
  isActive,
  drafts,
  aiDebug,
  navigate,
}) {
  const media = createMediaUI({ E, modal });
  const localPreviews = new Map();
  let direct;
  const uploadIds = new Map();
  const priorityNames = {
      low: "低",
      normal: "普通",
      high: "高",
      urgent: "紧急",
    },
    statusNames = { open: "待处理", pending: "跟进中", closed: "已结束" };
  const state = {
    active: null,
    filter: {
      status: "active",
      assignee: "all",
      unread: false,
      handoffPending: false,
      q: "",
    },
    offset: 0,
    items: [],
    total: 0,
    counts: {},
    members: [],
    selected: new Set(),
    detail: null,
    threadKey: "",
    headerKey: "",
    revision: 0,
    mounted: false,
    userId: null,
  };
  const requestIds = new Map(),
    sending = new Set();
  const uploading = new Set();
  let queryTimer,
    outbox,
    pending = [];
  const safe = (fn) => async (e) => {
    try {
      await fn(e);
    } catch (err) {
      toast(err.message);
    }
  };
  const options = (rows, value, blank = "未分配") =>
    `<option value="">${blank}</option>` +
    rows
      .filter((r) => r.active || r.id === value)
      .map(
        (r) =>
          `<option value="${r.id}" ${r.id === value ? "selected" : ""} ${r.active ? "" : "disabled"}>${E(r.name)}${!r.active ? "（已停用）" : r.workload ? " · " + r.workload + " 待处理" : ""}</option>`,
      )
      .join("");
  function params(paged = true) {
    const f = state.filter,
      p = new URLSearchParams();
    for (const [key, v] of Object.entries(f))
      if (v && v !== "all")
        p.set(key, ["unread", "handoffPending"].includes(key) ? "1" : v);
    if (paged) {
      p.set("paged", "1");
      p.set("limit", "40");
      p.set("offset", String(state.offset));
    }
    return p;
  }
  function saveFilters() {
    const { q, ...filters } = state.filter;
    try {
      localStorage.setItem("fc_inbox_" + getMe().id, JSON.stringify(filters));
    } catch {}
  }
  function ensureIdentity() {
    const me = getMe();
    if (state.userId !== me.id || state.userRole !== me.role) {
      outbox?.close();
      direct?.close();
      localPreviews.clear();
      const ownerId = me.id;
      const sendStaff = async (r) => {
        if (r.internal) throw Error("内部备注功能已移除，请移除这条旧待发记录");
        let response;
        if (r.file) {
          response = await fetch(
            "/api/conversations/" + r.conversationId + "/attachments",
            {
              method: "POST",
              headers: {
                "X-Expected-User": ownerId,
                "X-Filename": encodeURIComponent(r.filename),
                "X-Client-Id": r.id,
              },
              body: r.file,
            },
          );
        } else {
          response = await fetch(
            "/api/conversations/" + r.conversationId + "/messages",
            {
              method: "POST",
              headers: {
                "Content-Type": "application/json",
                "X-Expected-User": ownerId,
              },
              body: JSON.stringify({
                body: r.body,
                clientId: r.id,
              }),
            },
          );
        }
        if (!response.ok) {
          const d = await response.json();
          throw Object.assign(Error(d.error), { status: response.status });
        }
        refresh();
      };
      direct = createDirectMessages({
        persistence: createDirectPersistence("staff:" + ownerId),
        onError: (error) => toast(error.message),
        send: sendStaff,
        canSend: () => getMe()?.id === ownerId,
        onChange: () => paintDirect(),
        onConfirmed: (record, message) => {
          if (record.file && message.attachment) {
            media.seed(message.attachment.id, record.file);
            const preview = localPreviews.get(record.id);
            if (preview) media.releaseLocal(preview);
            localPreviews.delete(record.id);
          }
        },
      });
      outbox = createOutbox({
        owner: "staff:" + ownerId,
        canSend: () => getMe()?.id === ownerId,
        send: sendStaff,
        onChange: (rows) => {
          pending = rows;
          paintPending();
        },
      });
      state.userId = me.id;
      state.userRole = me.role;
      drafts.clear();
      media.clear();
      uploadIds.clear();
      state.filter = {
        status: "active",
        assignee: "all",
        priority: "all",
        unread: false,
        handoffPending: false,
        q: "",
      };
      state.offset = 0;
      requestIds.clear();
      sending.clear();
      uploading.clear();
      state.active = null;
      state.selected.clear();
      try {
        const f = JSON.parse(localStorage.getItem("fc_inbox_" + me.id) || "{}");
        for (const key of ["status", "assignee", "unread", "handoffPending"])
          if (Object.hasOwn(f, key)) state.filter[key] = f[key];
        if (["open","pending"].includes(state.filter.status)) state.filter.status = "active";
      } catch {}
    }
  }
  let mountRevision = 0;
  async function mount() {
    const mountId = ++mountRevision;
    ensureIdentity();
    const members = await api("/members");
    if (!isActive() || mountId !== mountRevision) return;
    state.members = members;
    document.querySelector("#view").innerHTML =
      `<div class="inbox inbox-v3 ${state.active ? "has-chat" : ""}"><section class="conversation-list"><div class="list-head"><div class="panel-head inbox-list-heading"><h2>会话收件箱 <span class="small" id="queue-total"></span></h2><button class="quiet" id="export-conversations" aria-label="导出当前会话筛选" title="导出 CSV">↧</button></div><input id="conversation-search" placeholder="搜索访客、主题或历史消息…" aria-label="搜索会话" value="${E(state.filter.q)}"><div class="queue-scopes"><button data-scope="mine" class="${state.filter.assignee === "mine" ? "active" : ""}">我负责</button><button data-scope="unassigned" class="${state.filter.assignee === "unassigned" ? "active" : ""}">待分配</button><button data-scope="ai" class="${state.filter.assignee === "ai" ? "active" : ""}">AI 接待</button><button data-scope="all" class="${state.filter.assignee === "all" ? "active" : ""}">全部</button></div><div class="tabs inbox-status-tabs">${[
        ["active", "进行中"],
        ["closed", "已结束"],
        ["all", "全部"],
      ]
        .map(
          ([key, name]) =>
            `<button data-status="${key}" class="${state.filter.status === key ? "active" : ""}">${name}<span data-status-count="${key}">0</span></button>`,
        )
        .join(
          "",
        )}</div><details class="inbox-filters"><summary>更多筛选 <span id="active-filter-count"></span></summary><div class="field"><label for="owner-filter">客服</label><select id="owner-filter"><option value="all">全部可见客服</option><option value="mine">我负责</option><option value="unassigned">待分配</option><option value="ai">AI 接待</option>${members
        .filter((m) => m.active)
        .map((m) => `<option value="${m.id}">${E(m.name)}</option>`)
        .join(
          "",
        )}</select></div><div class="filter-pair" hidden><div class="field"><label for="priority-filter">优先级</label><select id="priority-filter"><option value="all">全部优先级</option>${Object.entries(
        priorityNames,
      )
        .map(
          ([key, name]) =>
            `<option value="${key}" ${state.filter.priority === key ? "selected" : ""}>${name}</option>`,
        )
        .join(
          "",
        )}</select></div></div><div class="row"><label class="small row"><input class="switch" type="checkbox" id="unread-filter" ${state.filter.unread ? "checked" : ""}>仅未读</label><label class="small row"><input class="switch" type="checkbox" id="handoff-filter" ${state.filter.handoffPending ? "checked" : ""}>等待人工分配</label><button class="quiet small" id="reset-filters">重置筛选</button></div></details></div><div class="selection-toolbar"><label class="small row"><input type="checkbox" class="switch" id="select-page" aria-label="全选当前页">当前页</label><span class="small" id="selected-count">未选择</span><button id="bulk-manage" class="quiet small" disabled>批量处理</button></div><div id="conversations"></div><div class="queue-pagination"><button id="prev-page" aria-label="上一页">←</button><span id="page-info" class="small"></span><button id="next-page" aria-label="下一页">→</button></div></section><section class="chat" id="chat"></section><aside class="visitor-panel" id="visitor-panel"></aside></div>`;
    document.querySelector("#owner-filter").value = state.filter.assignee;
    for (const id of [
      "priority-filter",
      "bulk-priority",
      "visitor-priority",
      "dialog-priority",
    ])
      document.getElementById(id)?.closest(".field")?.remove();
    document
      .querySelectorAll("[data-scope]")
      .forEach(
        (b) => (b.onclick = () => setFilter("assignee", b.dataset.scope)),
      );
    document
      .querySelectorAll("[data-status]")
      .forEach(
        (b) => (b.onclick = () => setFilter("status", b.dataset.status)),
      );
    for (const [id, key] of [["owner-filter", "assignee"]])
      document.getElementById(id).onchange = (e) =>
        setFilter(key, e.target.value);
    document.querySelector("#unread-filter").onchange = (e) =>
      setFilter("unread", e.target.checked);
    document.querySelector("#handoff-filter").onchange = (e) =>
      setFilter("handoffPending", e.target.checked);
    document.querySelector("#conversation-search").oninput = (e) => {
      state.filter.q = e.target.value;
      clearTimeout(queryTimer);
      queryTimer = setTimeout(() => {
        state.offset = 0;
        state.selected.clear();
        refresh();
      }, 220);
    };
    document.querySelector("#reset-filters").onclick = () => {
      state.filter = {
        status: "active",
        assignee: "all",
        unread: false,
        handoffPending: false,
        q: "",
      };
      state.offset = 0;
      state.selected.clear();
      saveFilters();
      mount();
    };
    document.querySelector("#select-page").onchange = (e) => {
      state.selected.clear();
      if (e.target.checked)
        state.items.forEach((c) => state.selected.add(c.id));
      drawList();
    };
    document.querySelector("#bulk-manage").onclick = bulkDialog;
    document.querySelector("#prev-page").onclick = () => {
      state.offset = Math.max(0, state.offset - 40);
      state.selected.clear();
      refresh();
    };
    document.querySelector("#next-page").onclick = () => {
      state.offset += 40;
      state.selected.clear();
      refresh();
    };
    document.querySelector("#export-conversations").onclick = safe(
      async (e) => {
        const button = e.currentTarget;
        button.disabled = true;
        try {
          const r = await api("/conversations/export?" + params(false));
          const url = URL.createObjectURL(
              new Blob([r.content], { type: "text/csv;charset=utf-8" }),
            ),
            link = document.createElement("a");
          link.href = url;
          link.download = r.filename;
          document.body.append(link);
          link.click();
          link.remove();
          setTimeout(() => URL.revokeObjectURL(url), 1000);
          toast(
            r.truncated
              ? "已导出前 10,000 条，共 " + r.total + " 条"
              : "已导出 " + r.total + " 条会话",
          );
        } finally {
          button.disabled = false;
        }
      },
    );
    state.detail = null;
    state.threadKey = "";
    state.headerKey = "";
    showEmpty();
    await refresh();
  }
  function setFilter(key, value) {
    state.filter[key] = value;
    state.offset = 0;
    state.selected.clear();
    saveFilters();
    document.querySelector("#owner-filter").value = state.filter.assignee;
    document
      .querySelectorAll("[data-scope]")
      .forEach((b) =>
        b.classList.toggle("active", b.dataset.scope === state.filter.assignee),
      );
    document
      .querySelectorAll("[data-status]")
      .forEach((b) =>
        b.classList.toggle("active", b.dataset.status === state.filter.status),
      );
    refresh();
  }
  function showEmpty() {
    if (state.active) return;
    document.querySelector(".inbox")?.classList.remove("has-chat");
    document.querySelector("#chat").innerHTML =
      '<div class="empty"><div class="empty-symbol">▤</div><strong>选择一段对话</strong><p>集中处理客户咨询，让协作更有条理。</p></div>';
    document.querySelector("#visitor-panel").innerHTML =
      '<h2>访客资料</h2><p class="small">选择会话查看客户与处理信息。</p>';
  }
  async function refresh() {
    if (!isActive() || !document.querySelector("#conversations")) return;
    const revision = ++state.revision;
    try {
      const [list, members] = await Promise.all([
        api("/conversations?" + params()),
        api("/members"),
      ]);
      if (!isActive() || revision !== state.revision) return;
      state.members = members;
      const own = members.find((member) => member.id === getMe().id);
      if (own) {
        getMe().availability = own.availability;
        const select = document.querySelector("#own-availability");
        if (select) select.value = own.availability;
      }
      state.items = list.items;
      for (const tab of document.querySelectorAll(".queue-scopes [data-scope]")) {
        tab.querySelector("small")?.remove();
        const count = list.inboxCounts?.[tab.dataset.scope];
        if (count) {
          const badge = document.createElement("small");
          badge.textContent = count > 99 ? "99+" : String(count);
          tab.append(badge);
        }
      }
      state.total = list.total;
      state.counts = { ...list.counts, active: list.counts.open + list.counts.pending };
      for (const id of state.selected)
        if (!state.items.some((c) => c.id === id)) state.selected.delete(id);
      if (state.offset >= list.total && state.offset > 0) {
        state.offset = Math.max(0, state.offset - 40);
        return refresh();
      }
      drawList();
      if (state.active) await loadDetail(revision);
    } catch (err) {
      toast(err.message);
    }
  }
  function conversationBadge(c) {
    const closed = c.status === "closed";
    const ai = c.handlingMode === "ai";
    const unread = closed || ai ? 0 : c.unreadCount || 0;
    const tone = closed ? "closed" : ai ? "ai" : (unread > 0 || c.awaitingReply) ? "waiting" : "replied";
    const state = closed ? "已结束" : ai ? "AI 接待" : c.awaitingReply ? "待回复" : "已回复";
    const label = (c.needsHandoff ? "转人工，" : "") + state + (unread ? "，" + unread + " 条未读消息" : "");
    const content = unread ? (unread > 99 ? "99+" : unread) : closed ? "✓" : ai ? "✦" : "→";
    return `<span class="conversation-badge ${tone}" role="img" aria-label="${E(label)}" title="${E(label)}">${E(String(content))}</span>`;
  }
  function inboxTime(value) {
    if (!value) return "";
    const date = new Date(value);
    const minutes = Math.floor((Date.now() - date.getTime()) / 60000);
    if (minutes < 1) return "刚刚";
    if (minutes < 60) return minutes + "m";
    if (minutes < 1440) return Math.floor(minutes / 60) + "h";
    if (minutes < 10080) return Math.floor(minutes / 1440) + "d";
    return date.toLocaleDateString("zh-CN", { month: "numeric", day: "numeric" });
  }
  function visitorAvatar(code, url) {
    const photo = url ? `<img class="visitor-photo" referrerpolicy="no-referrer" loading="lazy" alt="" src="${E(url)}">` : "";
    const flag = /^[A-Z]{2}$/.test(code || "")
      ? String.fromCodePoint(...Array.from(code, letter => letter.charCodeAt(0) + 127397)) : "";
    return `<span class="visitor-silhouette" aria-hidden="true">${photo}${flag ? `<span>${flag}</span>` : ""}</span>`;
  }
  function drawList() {
    if (!isActive() || !document.querySelector("#conversations")) return;
    document.querySelector("#queue-total").textContent = state.total;
    document
      .querySelectorAll("[data-status-count]")
      .forEach(
        (s) => (s.textContent = state.counts[s.dataset.statusCount] || 0),
      );
    document.querySelector("#active-filter-count").textContent =
      [state.filter.unread, state.filter.handoffPending].filter(Boolean)
        .length || "";
    document.querySelector("#conversations").innerHTML = state.items.length
      ? state.items
          .map(
            (c) =>
              `<div class="conversation-row ${state.active === c.id ? "active" : ""} ${state.selected.has(c.id) ? "selected" : ""}"><input type="checkbox" class="conversation-select" data-select="${c.id}" aria-label="选择 ${E(c.name)} 的会话" ${state.selected.has(c.id) ? "checked" : ""}><button class="conversation" data-state="${c.handlingMode === "ai" ? "ai" : c.status}" data-attention="${c.awaitingReply ? "waiting" : ""}" data-conversation="${c.id}">${visitorAvatar(c.countryCode, c.avatarUrl)}<span class="conversation-summary"><span class="conversation-title"><strong>${E(c.name)}</strong><time>${inboxTime(c.latestMessageAt)}</time></span><span class="conversation-preview-line"><span class="preview">${c.lastMessageSource === "ai" ? "AI：" : c.lastMessageRole === "agent" && c.lastSenderId === getMe().id ? "我：" : ""}${E(c.preview || c.subject)}</span>${conversationBadge(c)}</span><span class="conversation-meta">${["high", "urgent"].includes(c.priority) ? `<span class="priority-pill ${c.priority}">${priorityNames[c.priority]}</span>` : ""}</span></span></button></div>`,
          )
          .join("")
      : '<div class="empty"><strong>暂无匹配会话</strong><p>可以调整筛选条件或等待新的客户咨询。</p></div>';
    document
      .querySelectorAll("[data-conversation]")
      .forEach((b) => (b.onclick = () => select(b.dataset.conversation)));
    document.querySelectorAll("[data-select]").forEach(
      (check) =>
        (check.onchange = () => {
          if (check.checked) state.selected.add(check.dataset.select);
          else state.selected.delete(check.dataset.select);
          updateSelection();
        }),
    );
    updateSelection();
    document.querySelector("#prev-page").disabled = state.offset === 0;
    document.querySelector("#next-page").disabled =
      state.offset + 40 >= state.total;
    document.querySelector("#page-info").textContent = state.total
      ? `${state.offset + 1}–${Math.min(state.offset + 40, state.total)} / ${state.total}`
      : "0 条会话";
  }
  function updateSelection() {
    document.querySelector("#selected-count").textContent = state.selected.size
      ? "已选 " + state.selected.size + " 项"
      : "未选择";
    document.querySelector("#bulk-manage").disabled = !state.selected.size;
    const all = document.querySelector("#select-page");
    all.checked =
      !!state.items.length &&
      state.items.every((c) => state.selected.has(c.id));
    all.indeterminate = !!state.selected.size && !all.checked;
    document
      .querySelectorAll(".conversation-row")
      .forEach((row) =>
        row.classList.toggle(
          "selected",
          row.querySelector("[data-select]").checked,
        ),
      );
  }
  async function select(id) {
    state.active = id;
    state.detail = null;
    state.threadKey = "";
    state.headerKey = "";
    document.querySelector(".inbox").classList.add("has-chat");
    await refresh();
  }
  function bulkDialog() {
    const selected = state.items.filter((c) => state.selected.has(c.id)),
      versions = Object.fromEntries(selected.map((c) => [c.id, c.revision]));
    const o = modal(
      "批量处理 " + selected.length + " 个会话",
      `<div class="field"><label for="bulk-status">状态</label><select id="bulk-status" name="status"><option value="keep">保持不变</option>${Object.entries(
        statusNames,
      )
        .map(([k, v]) => `<option value="${k}">${v}</option>`)
        .join(
          "",
        )}</select></div><div class="field"><label for="bulk-assignee">分配给</label><select id="bulk-assignee" name="assignee"><option value="keep">保持不变</option>${options(state.members, "")}</select></div><div class="field"><label for="bulk-priority">优先级</label><select id="bulk-priority" name="priority"><option value="keep">保持不变</option>${Object.entries(
        priorityNames,
      )
        .map(([k, v]) => `<option value="${k}">${v}</option>`)
        .join("")}</select></div>`,
      "应用更改",
      async (b) => {
        const changes = {};
        for (const key of ["status", "assignee", "priority"])
          if (b[key] !== "keep") changes[key] = b[key];
        if (!Object.keys(changes).length) throw Error("请选择需要更改的项目");
        await api("/conversations/bulk", {
          method: "POST",
          body: JSON.stringify({
            ids: selected.map((c) => c.id),
            versions,
            changes,
          }),
        });
        const completed =
          changes.status === "closed" &&
          selected.some((c) => c.id === state.active);
        state.selected.clear();
        toast("已更新 " + selected.length + " 个会话");
        if (completed)
          return await advanceQueue(
            state.active,
            selected.map((c) => c.id),
          );
        await refresh();
      },
    );
  }
  async function advanceQueue(completedId, excluded = []) {
    state.active = nextConversation(state.items, completedId, excluded);
    state.detail = null;
    state.headerKey = state.threadKey = "";
    if (!state.active) showEmpty();
    await refresh();
    if (!isActive()) return;
    if (!state.active) {
      state.active = nextConversation(state.items, completedId, excluded);
      if (state.active) {
        document.querySelector(".inbox")?.classList.add("has-chat");
        await loadDetail(state.revision);
        drawList();
      }
    }
  }
  async function change(changes, expectedRevision, conversationId) {
    const c = state.detail?.conversation;
    if (!c || (conversationId && c.id !== conversationId))
      throw Error("当前会话已变化，请重新打开后操作");
    await api("/conversations/" + c.id, {
      method: "PATCH",
      body: JSON.stringify({
        ...changes,
        expectedRevision: expectedRevision ?? c.revision,
      }),
    });
    if (
      getMe().role !== "admin" &&
      changes.assignee &&
      changes.assignee !== getMe().id
    ) {
      state.active = null;
      state.detail = null;
      showEmpty();
      toast("会话已转交");
    }
    if (changes.status === "closed" && state.active === c.id)
      return await advanceQueue(c.id);
    await refresh();
  }
  async function loadDetail(revision) {
    const id = state.active;
    let data;
    try {
      data = await api("/conversations/" + id);
    } catch (err) {
      if (isActive() && state.active === id) {
        state.active = null;
        state.detail = null;
        showEmpty();
        toast(err.message);
      }
      return;
    }
    if (!isActive() || revision !== state.revision || state.active !== id)
      return;
    const previous = state.detail?.conversation;
    const initial = previous?.id !== id;
    if (
      !initial &&
      previous.status !== "closed" &&
      data.conversation.status === "closed"
    ) {
      await advanceQueue(id);
      return;
    }
    state.detail = data;
    const c = data.conversation;
    if (initial) {
      document.querySelector("#chat").innerHTML =
        `<div class="chat-head" id="chat-head"></div><p id="chat-list-context" class="chat-list-context small" hidden>当前会话不在左侧筛选结果或当前页中。</p><div class="messages" id="messages"></div><div id="staff-outbox"></div><div id="automation-banner" class="automation-banner" hidden></div><form class="composer" id="reply-form"><input id="staff-file" type="file" hidden><textarea id="reply" name="body" placeholder="输入回复内容…" aria-label="回复消息" required maxlength="10000"></textarea><div class="composer-footer"><div class="row composer-actions"><button type="button" class="quiet small" id="upload-attachment" aria-label="上传并发送附件">⌁ 附件</button><button type="button" class="quiet small" id="quick-replies">快捷回复</button><button type="button" class="quiet small" id="ai-draft">✧ AI 草稿</button></div><button class="primary" id="send-reply" type="submit">发送 ↗</button></div></form>`;
      document.querySelector("#upload-attachment").onclick = () =>
        document.querySelector("#staff-file").click();
      document.querySelector("#staff-file").onchange = safe(async (event) => {
        const file = event.target.files[0];
        if (!file || uploading.has(id)) return;
        if (!file.size || file.size > 8 * 1024 * 1024)
          throw Error("请选择不超过 8 MB 的非空文件");
        direct.enqueue({
          conversationId: id,
          file,
          filename: file.name,
        });
        const thread = document.querySelector("#messages");
        if (thread) thread.scrollTop = thread.scrollHeight;
        event.target.value = "";
      });
      const textarea = document.querySelector("#reply");
      textarea.value = drafts.get(id) || "";
      textarea.oninput = (e) => drafts.set(id, e.target.value);
      document.querySelector("#reply-form").onsubmit = safe(async (e) => {
        e.preventDefault();
        if (sending.has(id)) return;
        const form = e.currentTarget,
          text = form.body.value.trim();
        if (!text) return;
        sending.add(id);
        try {
          direct.enqueue({
            conversationId: id,
            body: text,
          });
          const thread = document.querySelector("#messages");
          if (thread) thread.scrollTop = thread.scrollHeight;
          drafts.delete(id);
          if (state.active === id) {
            form.body.value = "";
            form.body.dispatchEvent(new Event("input", { bubbles: true }));
          }
        } finally {
          sending.delete(id);
        }
      });
      bindComposer(document.querySelector("#reply-form"));
      document.querySelector("#quick-replies").onclick = () => replyChooser(c);
      document.querySelector("#ai-draft").onclick = () => aiDebug(null, id);
      drawVisitor(c);
    }
    if (
      !initial &&
      JSON.stringify([previous.name, previous.email, previous.profile]) !==
        JSON.stringify([c.name, c.email, c.profile])
    )
      drawVisitor(c);
    const headerKey = JSON.stringify([
      c.subject,
      c.status,
      c.assignee,
      c.assignment,
      state.members,
      c.name,
    ]);
    if (headerKey !== state.headerKey) {
      state.headerKey = headerKey;
      document.querySelector("#chat-head").innerHTML =
        `<div class="chat-heading"><button class="quiet chat-back" id="back-list" aria-label="返回会话列表">←</button>${c.avatarUrl ? visitorAvatar(null, c.avatarUrl) : ""}<div><strong>${E(c.name)} <span class="badge neutral">${statusNames[c.status]}</span></strong><button class="quiet small" id="edit-subject" title="编辑主题">${E(c.subject)} ✎</button>${c.assignment ? `<p class="small" aria-live="polite">${E(c.assignment.label)}${c.assignment.waiting ? " · 排队 " + c.assignment.position + " · 等待 " + Math.floor(c.assignment.waitingSeconds / 60) + " 分钟" : ""}</p>` : ""}</div></div><div class="row chat-actions"><button class="quiet" id="show-visitor">访客资料</button><button id="show-assistance">诊断与修复</button><button id="show-handover">交接与结果</button>${!c.assignee && c.status !== "closed" ? '<button id="claim-conversation" type="button">接入会话</button>' : ""}<select id="chat-owner" aria-label="分配客服">${options(state.members, c.assignee)}</select><select id="chat-status" aria-label="会话状态">${Object.entries(
          statusNames,
        )
          .map(
            ([key, value]) =>
              `<option value="${key}" ${c.status === key ? "selected" : ""}>${value}</option>`,
          )
          .join(
            "",
          )}</select><button id="follow" class="${c.status === "closed" ? "" : "quiet"}">${c.status === "closed" ? "重新打开" : "结束会话"}</button></div>`;
      document.querySelector("#show-handover").onclick = safe(async () => {
        const summary = await api("/conversations/" + c.id + "/handover");
        modal(
          "交接摘要与处理结果",
          `<p>${E(summary.assignment.label)}${summary.assignment.waiting ? " · 排队第 " + summary.assignment.position + " 位 · 等待 " + Math.floor(summary.assignment.waitingSeconds / 60) + " 分钟" : ""}</p>${summary.handoffReason ? `<p>转接原因：${E(summary.handoffReason)}</p>` : ""}<h3>已知设备</h3><p>${E(
            Object.entries(summary.visitor.device)
              .map(([k, v]) => k + ": " + v)
              .join(" · ") || "暂无设备信息",
          )}</p><h3>最近问题</h3>${summary.questions.map((m) => `<p>${E(m.body)}</p>`).join("")}<h3>有效授权</h3><p>${
            Object.values(summary.consents)
              .filter(Boolean)
              .map(
                (g) =>
                  E(g.scope === "query" ? "信息查询" : "修复操作") +
                  " · " +
                  E(new Date(g.expires).toLocaleString()),
              )
              .join("；") || "暂无有效授权"
          }</p><h3>诊断与操作</h3>${summary.diagnostics.map((r) => `<p>${E(r.capability)} · ${E(r.status)} · ${E(r.created)}${r.summary ? " · " + E(r.summary) : ""}</p>`).join("")}${summary.repairs.map((r) => `<p>${E(r.operation)} · ${E(r.status)} · ${E(r.result.outcome || "待核实")}${r.result.summary ? " · " + E(r.result.summary) : ""}</p>`).join("")}<label>处理结果<select name="resolved"><option value="">暂不登记</option><option value="yes" ${summary.outcome?.resolved === 1 ? "selected" : ""}>已解决</option><option value="no" ${summary.outcome?.resolved === 0 ? "selected" : ""}>未解决</option></select></label><label><input type="checkbox" name="candidate"> 提交知识改进，交由管理员审核</label><label>问题<input name="question" maxlength="2000" value="${E(summary.questions.at(-1)?.body?.slice(0, 2000) || c.subject)}"></label><label>建议答案<textarea name="answer" maxlength="12000" rows="3"></textarea></label>`,
          "保存",
          async (data) => {
            if (data.resolved)
              await api("/conversations/" + c.id + "/outcome", {
                method: "POST",
                body: JSON.stringify({ resolved: data.resolved === "yes" }),
              });
            if (data.candidate)
              await api("/conversations/" + c.id + "/knowledge-candidate", {
                method: "POST",
                body: JSON.stringify({
                  question: data.question,
                  answer: data.answer,
                }),
              });
            toast("已保存处理记录");
          },
        );
      });
      document.querySelector("#show-assistance").onclick = () =>
        openAssistance({ api, E, modal, toast, conversationId: c.id });
      document.querySelector("#back-list").onclick = () => {
        state.active = null;
        state.detail = null;
        showEmpty();
        drawList();
      };
      document.querySelector("#edit-subject").onclick = () =>
        modal(
          "编辑会话主题",
          `<div class="field"><label for="conversation-subject">主题</label><input id="conversation-subject" name="subject" maxlength="200" value="${E(c.subject)}" required></div>`,
          "保存",
          (b) => change(b),
        );
      document.querySelector("#claim-conversation")?.addEventListener(
        "click",
        safe(() => change({ assignee: getMe().id })),
      );
      document.querySelector("#chat-owner").onchange = safe((e) =>
        change({ assignee: e.target.value }),
      );
      document.querySelector("#chat-status").onchange = safe((e) =>
        change({ status: e.target.value }),
      );
      document.querySelector("#follow").onclick = safe(() =>
        change({ status: c.status === "closed" ? "open" : "closed" }),
      );
      document.querySelector("#show-visitor").onclick = () =>
        visitorDialog(state.detail.conversation);
    }
    document.querySelector("#chat-list-context").hidden = state.items.some(
      (item) => item.id === c.id,
    );
    paintPending();
    direct?.reconcile(data.messages, c.id);
    const threadKey = JSON.stringify([data.messages, data.receipts]);
    if (threadKey !== state.threadKey) {
      const el = document.querySelector("#messages"),
        atBottom =
          !state.threadKey ||
          el.scrollHeight - el.scrollTop - el.clientHeight < 90;
      state.threadKey = threadKey;
      el.innerHTML = data.messages.length
        ? withMessageDays(
            data.messages,
            (m) =>
              `<div class="message ${m.role}"><div class="bubble ${m.attachment ? "attachment-bubble" : ""}">${m.attachment ? media.render(m.attachment) : renderMessage(m.body, { plain: m.role === "visitor" || m.role === "note" })}</div><div class="small">${E(m.role === "visitor" ? c.name : m.role === "note" ? (m.senderName || "客服") + " · 内部备注" : m.source === "ai" ? "AI 助手" : m.source === "system" ? "系统" : m.senderName || "客服")} · ${new Date(m.created).toLocaleTimeString("zh-CN", { hour: "2-digit", minute: "2-digit" })}${m.role === "agent" && m.source !== "system" ? " " + receiptMarkup(m.seq, data.receipts) : ""}</div></div>`,
          )
        : '<p class="small thread-welcome">对话已建立，等待访客消息。</p>';
      media.bind(el);
      bindMessageActions(el, (text) => {
        const input = document.querySelector("#reply");
        if (input) {
          input.value = text;
          input.focus();
        }
      });
      if (atBottom) el.scrollTop = el.scrollHeight;
    }
    paintDirect();
    acknowledgeThread(data);
    const automation = data.automation || {},
      banner = document.querySelector("#automation-banner");
    banner.hidden = automation.mode !== "ai";
    if (automation.mode === "ai") {
      banner.innerHTML = `<span>✧ ${automation.typing ? "AI 正在生成回复" : "AI 助手正在接待"}${automation.draft ? " · " + E(automation.draft.slice(0, 100)) : ""}</span><button type="button" id="takeover-ai">人工接管</button>`;
      banner.querySelector("button").onclick = safe(async () => {
        await api("/conversations/" + id + "/handoff", {
          method: "POST",
          body: JSON.stringify({ expectedRevision: c.revision }),
        });
        toast("已接管会话，自动回复已停止");
        await refresh();
      });
    }
    if (automation.mode !== "ai" && c.status !== "closed") {
      const transfer = automation.handoffRequested && c.handoff_reason !== "客服主动接管";
      banner.hidden = !transfer && !automation.canResumeAI && !!c.assignee;
      banner.innerHTML = `<span>${E(transfer ? c.handoff_reason : c.assigneeName || "等待接待")}</span>
        ${transfer && automation.summary ? `<details><summary>接待摘要</summary><div style="white-space:pre-line">${E(automation.summary)}</div></details>` : ""}
        ${!c.assignee ? '<button data-action="handoff">接待</button>' : ""}
        ${automation.canResumeAI ? '<button data-action="resume-ai">交还 AI</button>' : ""}`;
      for (const button of banner.querySelectorAll("[data-action]")) {
        button.onclick = safe(async () => {
          if (button.dataset.action === "resume-ai" && !confirm("由 AI 接待下一条客户消息？")) return;
          await api("/conversations/" + id + "/" + button.dataset.action, {
            method: "POST", body: JSON.stringify({expectedRevision:c.revision}),
          });
          await refresh();
        });
      }
    }
    document.querySelector("#upload-attachment").disabled =
      c.status === "closed" || uploading.has(id);
    document.querySelector("#reply").disabled = c.status === "closed";
    document.querySelector("#send-reply").disabled =
      c.status === "closed" || sending.has(id);
  }
  function formatVisitorValue(key, value) {
    const text = String(value).trim();
    if (key === "traffic_reset_days_left" && /^-?\d+$/.test(text)) return text + " 天";
    if (key !== "plan_expired_at" || !/T.*(Z|[+-]\d\d:\d\d)$/i.test(text)) return text;
    const date = new Date(text);
    if (Number.isNaN(date.getTime())) return text;
    const parts = new Intl.DateTimeFormat("zh-CN", {
      timeZone: "Asia/Shanghai", year: "numeric", month: "numeric", day: "numeric",
      hour: "2-digit", minute: "2-digit", hourCycle: "h23",
    }).formatToParts(date);
    const {year, month, day, hour, minute} = Object.fromEntries(parts.map(p => [p.type, p.value]));
    return `${year}年${month}月${day}日 ${hour}:${minute}（北京时间）`;
  }
  function profileDetails(profile = {}) {
    const labels = {
      displayName: "姓名",
      phone: "电话",
      company: "公司",
      jobTitle: "职位",
      source: "来源",
      timezone: "时区",
      platform: "平台",
      device: "设备",
      os: "操作系统",
      client_version: "客户端版本",
      plan_name: "套餐名称",
      plan_expired_at: "套餐到期时间",
      traffic_used: "已用流量",
      traffic_total: "总流量",
      traffic_reset_days_left: "距流量重置",
      wallet_balance: "钱包余额",
      commission_balance: "佣金余额",
      user_ip: "用户 IP",
      user_ip_region: "IP 地区",
      user_ip_isp: "运营商",
      browser: "浏览器",
      language: "语言",
      location: "地区",
    };
    const rows = Object.entries(labels).map(([key, label]) => {
      const values = [profile[key], profile.custom?.[key]];
      if (key === "client_version") values.push(profile.appVersion);
      const value = values.find(v => v != null && String(v).trim() !== "");
      if (value === undefined) return "";
      return `<div class="visitor-info-row"><dt>${label}</dt><dd>${E(formatVisitorValue(key, value))}</dd></div>`;
    }).join("");
    return rows ? `<section class="visitor-info-section"><h3>用户资料</h3><dl>${rows}</dl></section>` : "";
  }
  function drawVisitor(c) {
    const email = c.email?.trim() || "";
    const profile = c.profile || {};
    let panelWidth = 320;
    try {
      const saved = Number(localStorage.getItem("fc_visitor_panel_width"));
      if (saved >= 280 && saved <= 600) panelWidth = saved;
    } catch {}
    document
      .querySelector(".inbox")
      .style.setProperty("--visitor-panel-width", `${panelWidth}px`);
    document.querySelector("#visitor-panel").innerHTML =
      `<div class="visitor-panel-toolbar"><strong>访客资料</strong><details><summary>调整宽度</summary><label for="visitor-panel-width">资料栏宽度</label><input id="visitor-panel-width" type="range" min="280" max="600" step="10" value="${panelWidth}"></details></div><div class="visitor-profile-head">${visitorAvatar(c.countryCode, c.avatarUrl)}<div><h2>${E(c.name)}</h2><span class="small">${profile.platform ? E(profile.platform) : "访客"} · 访客资料</span></div></div><section class="visitor-info-section"><h3>联系信息</h3><dl><div class="visitor-info-row"><dt>邮箱</dt><dd class="visitor-email"><span>${E(email || "未提供")}</span>${email ? '<button type="button" id="copy-visitor-email" aria-label="复制邮箱" title="复制邮箱"><svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><rect x="8" y="8" width="13" height="13" rx="2"/><path d="M16 5V4a2 2 0 0 0-2-2H4a2 2 0 0 0-2 2v10a2 2 0 0 0 2 2h1"/></svg></button>' : ""}</dd></div></dl></section>${profileDetails(profile)}<section class="visitor-info-section"><div class="field"><label for="visitor-priority">优先级</label><select id="visitor-priority">${Object.entries(
        priorityNames,
      )
        .map(([k, v]) => `<option value="${k}">${v}</option>`)
        .join("")}</select></div></section>`;
    document.querySelector("#copy-visitor-email")?.addEventListener("click", async () => {
      try {
        await navigator.clipboard.writeText(email);
        toast("已复制");
      } catch {
        toast("复制失败，请手动复制邮箱");
      }
    });
    document.querySelector("#visitor-panel-width").oninput = (event) => {
      const width = event.target.value;
      document
        .querySelector(".inbox")
        .style.setProperty("--visitor-panel-width", `${width}px`);
      try {
        localStorage.setItem("fc_visitor_panel_width", width);
      } catch {}
    };
    const historyButton = document.createElement("button");
    historyButton.type = "button";
    historyButton.className = "visitor-history-button";
    historyButton.textContent = "查看历史会话";
    historyButton.onclick = safe(() => visitorHistory(c));
    document.querySelector("#visitor-panel").append(historyButton);
    const editProfileButton = document.createElement("button");
    editProfileButton.type = "button";
    editProfileButton.className = "visitor-history-button";
    editProfileButton.textContent = "编辑用户资料";
    editProfileButton.onclick = () => editVisitorProfile(c);
    document.querySelector("#visitor-panel").append(editProfileButton);
  }
  function editVisitorProfile(c, onSaved = () => {}) {
    const profile = c.profile || {};
    const field = (key, label) =>
      `<div class="field"><label>${label}<input name="${key}" maxlength="200" value="${E(profile[key] || "")}"></label></div>`;
    modal(
      "编辑用户资料",
      `${field("displayName", "姓名")}${field("phone", "电话")}${field("company", "公司")}${field("jobTitle", "职位")}<p class="small">设备和来源等其他资料会保留。资料变更不会合并访客身份。</p>`,
      "保存",
      async (b) => {
        await api("/conversations/" + c.id + "/visitor-profile", {
          method: "PATCH",
          body: JSON.stringify({
            expectedRevision: c.profile_revision,
            profile: {
              displayName: b.displayName,
              phone: b.phone,
              company: b.company,
              jobTitle: b.jobTitle,
            },
          }),
        });
        toast("用户资料已保存");
        await refresh();
        onSaved(state.detail?.conversation);
      },
    );
  }
  async function visitorHistory(c, parentDialog = null) {
    const rows = await api(
      "/visitors/" + encodeURIComponent(c.visitor_id) + "/conversations",
    );
    const o = modal(
      "历史会话 · " + c.name,
      `<p class="small">仅显示当前访客身份下、你有权查看的会话。相同邮箱不会自动合并身份。</p><div class="visitor-history-list">${rows.map((item) => `<button type="button" data-history-id="${E(item.id)}"><strong>${E(item.subject || "未命名会话")}</strong><span class="small">${E(statusNames[item.status] || item.status)} · ${E(new Date(item.updated).toLocaleString())}${item.id === c.id ? " · 当前会话" : ""}</span></button>`).join("")}</div>`,
      "关闭",
    );
    o.querySelectorAll("[data-history-id]").forEach((button) => {
      button.onclick = () => {
        const id = button.dataset.historyId;
        o.querySelector("[data-close]").click();
        if (id !== state.active) {
          parentDialog?.querySelector("[data-close]").click();
          select(id);
        }
      };
    });
  }
  function visitorDialog(c) {
    const o = modal(
      "访客与会话",
      `${visitorAvatar(c.countryCode, c.avatarUrl)}<h3>${E(c.name)}</h3><p class="small">${E(c.email || "未提供邮箱")} · 访客资料</p><div id="dialog-profile-details">${profileDetails(c.profile || {})}</div><div class="row"><button type="button" id="dialog-history">查看历史会话</button><button type="button" id="dialog-edit-profile">编辑用户资料</button></div><div class="field"><label for="dialog-status">状态</label><select name="status" id="dialog-status">${Object.entries(
        statusNames,
      )
        .map(
          ([k, v]) =>
            `<option value="${k}" ${c.status === k ? "selected" : ""}>${v}</option>`,
        )
        .join("")}</select></div>`,
      "保存",
      async (b) => {
        await change(b, c.revision, c.id);
      },
    );
    o.querySelector("#dialog-history").onclick = safe(() =>
      visitorHistory(c, o),
    );
    o.querySelector("#dialog-edit-profile").onclick = () =>
      editVisitorProfile(state.detail?.conversation || c, (updated) => {
        if (updated?.id === c.id && o.isConnected)
          o.querySelector("#dialog-profile-details").innerHTML = profileDetails(
            updated.profile || {},
          );
      });
  }
  async function replyChooser(c) {
    try {
      const rows = await api("/quick-replies");
      const o = modal(
        "插入快捷回复",
        '<input id="quick-query" aria-label="搜索话术" placeholder="搜索分类或回复内容…"><div id="quick-options" class="global-results"></div>',
        "关闭",
      );
      const draw = (q) => {
        const list = rows.filter((r) =>
          (r.category + r.body).toLowerCase().includes(q.toLowerCase()),
        );
        o.querySelector("#quick-options").innerHTML = list.length
          ? list
              .map(
                (r) =>
                  `<button type="button" class="search-result" data-insert-reply="${r.id}"><strong><span class="badge neutral">${E(r.category)}</span></strong><span class="small">${E(r.body.slice(0, 160))}</span></button>`,
              )
              .join("")
          : '<p class="small">暂无匹配话术。管理员可在快捷回复页面维护。</p>';
        o.querySelectorAll("[data-insert-reply]").forEach(
          (b) =>
            (b.onclick = () => {
              if (state.active !== c.id) return toast("当前会话已变化");
              const text = rows
                  .find((r) => r.id === b.dataset.insertReply)
                  .body.replaceAll("{{visitor.name}}", c.name)
                  .replaceAll("{{agent.name}}", getMe().name),
                input = document.querySelector("#reply");
              input.value = (input.value ? input.value + "\n" : "") + text;
              input.dispatchEvent(new Event("input", { bubbles: true }));
              o.querySelector("[data-close]").click();
              input.focus();
            }),
        );
      };
      draw("");
      o.querySelector("#quick-query").oninput = (e) => draw(e.target.value);
    } catch (e) {
      toast(e.message);
    }
  }
  function open(id) {
    ensureIdentity();
    state.filter = {
      status: "all",
      assignee: "all",
      priority: "all",
      unread: false,
      handoffPending: false,
      q: "",
    };
    state.active = id;
    state.offset = 0;
    state.detail = null;
    state.threadKey = "";
    state.headerKey = "";
    if (isActive()) mount();
    else navigate("inbox");
  }
  function paintPending() {
    const el = document.querySelector("#staff-outbox");
    if (!el || !outbox) return;
    const rows = pending.filter((r) => r.conversationId === state.active);
    el.innerHTML = outboxHTML(rows, E);
    bindOutbox(el, outbox);
  }
  function paintDirect() {
    const el = document.querySelector("#messages");
    if (!el || !direct) return;
    el.querySelectorAll("[data-staff-direct]").forEach((n) => n.remove());
    const all = direct.list();
    const ids = new Set(all.map((r) => r.id));
    for (const [id, url] of localPreviews)
      if (!ids.has(id)) {
        media.releaseLocal(url);
        localPreviews.delete(id);
      }
    const rows = all.filter((r) => r.conversationId === state.active);
    if (rows.length) el.querySelector(".thread-welcome")?.remove();
    for (const r of rows) {
      const node = document.createElement("div");
      node.className = "message agent";
      node.dataset.staffDirect = r.id;
      let content = E(r.body || r.filename || "");
      if (r.file?.type.startsWith("image/")) {
        if (!localPreviews.has(r.id))
          localPreviews.set(r.id, media.localPreview(r.file));
        content = `<img src="${E(localPreviews.get(r.id))}" alt="${E(r.filename)}" style="max-width:240px;max-height:280px">`;
      }
      node.innerHTML = `<div class="bubble">${content}</div><div class="small">${new Date(r.created).toLocaleTimeString(undefined, { hour: "2-digit", minute: "2-digit" })} · ${r.state === "failed" ? '<button type="button" data-retry-direct>发送失败，点击重试</button><button type="button" data-discard-direct>移除待发记录</button>' : r.state === "sent" ? "已发送" : "发送中…"}</div>`;
      node
        .querySelector("[data-retry-direct]")
        ?.addEventListener("click", () => direct.retry(r.id));
      node
        .querySelector("[data-discard-direct]")
        ?.addEventListener("click", () => direct.discard(r.id));
      const image = node.querySelector("img");
      if (image) {
        image.style.cursor = "zoom-in";
        image.onclick = () =>
          modal(
            "图片预览",
            `<img src="${E(image.src)}" alt="${E(r.filename)}" style="display:block;margin:auto;max-width:100%;max-height:75vh;object-fit:contain">`,
            "关闭",
          );
      }
      el.append(node);
    }
  }
  const acknowledgements = new Map();
  async function acknowledgeThread(data) {
    if (!data?.receipts || !state.active || !getMe()) return;
    const id = data.conversation.id,
      seq = data.receipts.lastSeq,
      el = document.querySelector("#messages"),
      read =
        document.visibilityState === "visible" &&
        el &&
        el.scrollHeight - el.scrollTop - el.clientHeight < 90
          ? seq
          : 0;
    const key = getMe().id + "|" + id,
      prior = acknowledgements.get(key) || { delivered: 0, read: 0 };
    if (seq <= prior.delivered && read <= prior.read) return;
    acknowledgements.set(key, {
      delivered: seq,
      read: Math.max(read, prior.read),
    });
    try {
      await api("/conversations/" + id + "/receipts", {
        method: "POST",
        body: JSON.stringify({
          deliveredSeq: seq,
          readSeq: Math.max(read, prior.read),
        }),
      });
    } catch {
      acknowledgements.delete(key);
    }
  }
  document.addEventListener("visibilitychange", () => {
    if (isActive() && state.detail) acknowledgeThread(state.detail);
  });
  document.addEventListener(
    "scroll",
    (e) => {
      if (e.target?.id === "messages" && isActive() && state.detail)
        acknowledgeThread(state.detail);
    },
    true,
  );
  return {
    mount,
    get activeId() {
      return state.active;
    },
    refresh,
    open,
    close() {
      outbox?.close();
      direct?.close();
      localPreviews.clear();
      media.clear();
      pending = [];
      acknowledgements.clear();
    },
  };
}

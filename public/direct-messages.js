import { randomId } from "./ids.js";
export function createDirectMessages({
  send,
  onChange = () => {},
  canSend = () => true,
  onConfirmed = () => {},
  persistence,
  onError = () => {},
}) {
  const records = new Map();
  let closed = false,
    persistenceWork = Promise.resolve();
  const confirmed = new Set();
  const persist = (task) => {
    persistenceWork = persistenceWork.catch(() => {}).then(task);
    return persistenceWork;
  };
  const save = (r) =>
    persist(async () => {
      if (!closed && canSend() && records.get(r.id) === r)
        await persistence?.save(r);
    });
  const notify = () => {
    if (!closed) onChange([...records.values()]);
  };
  async function retry(id) {
    const r = records.get(id);
    if (!r || r.active || r.state === "sent" || closed || !canSend()) return;
    r.active = true;
    r.state = "sending";
    r.error = "";
    notify();
    try {
      if (persistence) await save(r);
      if (closed || !canSend() || records.get(id) !== r) return;
      await send(r);
      if (records.get(id) === r) {
        r.state = "sent";
        notify();
        if (persistence) await save(r).catch(onError);
      }
    } catch (e) {
      if (records.get(id) === r) {
        r.state = "failed";
        r.error = e.message;
        notify();
        if (persistence) await save(r).catch(onError);
      }
    } finally {
      r.active = false;
    }
  }
  const ready = persistence
    ? persistence
        .load()
        .then((rows) => {
          if (closed || !canSend()) return;
          for (const row of rows) {
            if (confirmed.has(row.conversationId + "|" + row.id)) {
              void persist(() => persistence.remove(row.id)).catch(onError);
              continue;
            }
            if (!records.has(row.id))
              records.set(row.id, {
                ...row,
                active: false,
                state: row.state === "sent" ? "sent" : "failed",
                error: row.error || "上次发送状态待确认，点击重试",
              });
          }
          notify();
        })
        .catch(onError)
    : Promise.resolve();
  return {
    ready,
    enqueue(message) {
      if (closed || !canSend()) throw Error("登录身份已变化，请重新登录");
      const id = randomId();
      records.set(id, {
        ...message,
        id,
        state: "sending",
        created: Date.now(),
        active: false,
      });
      notify();
      void retry(id);
      return id;
    },
    retry,
    discard(id) {
      const r = records.get(id);
      if (!r || r.active || r.state !== "failed") return;
      records.delete(id);
      notify();
      if (persistence)
        void persist(() => persistence.remove(id)).catch(onError);
    },
    reconcile(messages, conversationId) {
      for (const m of messages) {
        if (m.client_id) confirmed.add(conversationId + "|" + m.client_id);
        const r = records.get(m.client_id);
        if (r && r.conversationId === conversationId) {
          onConfirmed(r, m);
          records.delete(r.id);
          if (persistence)
            void persist(() => persistence.remove(r.id)).catch(onError);
        }
      }
    },
    list: () => [...records.values()],
    close() {
      closed = true;
      records.clear();
    },
  };
}

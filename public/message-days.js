import { escapeMessage, renderMessage } from "./message-renderer.js";

export function withMessageDays(
  messages,
  render,
  locale = globalThis.document?.documentElement.lang || undefined,
) {
  let previous = "";
  return messages
    .map((message) => {
      const date = new Date(message.created);
      const valid = !Number.isNaN(date.getTime());
      const key = valid
        ? `${date.getFullYear()}-${date.getMonth()}-${date.getDate()}`
        : "";
      const separator =
        key && key !== previous
          ? `<div class="message-day" role="separator">${date.toLocaleDateString(locale, { year: "numeric", month: "long", day: "numeric" })}</div>`
          : "";
      if (key) previous = key;
      if (message.source === "welcome") {
        return separator + `<div class="conversation-event" data-welcome>${renderMessage(message.body)}</div>`;
      }
      if (message.source === "system") {
        return separator + `<div class="conversation-event"><span class="event-text">${escapeMessage(message.body)}</span></div>`;
      }
      return separator + render(message);
    })
    .join("");
}

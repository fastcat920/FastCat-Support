// Only return images from configured panel origins or the existing email avatar service.
export function panelOrigins(db) {
  const rows = db.prepare("SELECT origins FROM access_channels WHERE enabled=1 AND type='web'").all();
  const sources = new Set();
  for (const row of rows) {
    for (const origin of JSON.parse(row.origins || "[]")) {
      if (typeof origin !== "string" || !origin.startsWith("https://")) continue;
      try {
        const url = new URL(origin);
        if (url.origin === origin) sources.add(origin);
      } catch { /* Ignore invalid legacy channel origins. */ }
    }
  }
  return sources;
}

export function visitorAvatarURL(value, origins) {
  if (typeof value !== "string" || value.length > 500) return null;
  try {
    const url = new URL(value);
    if (url.protocol !== "https:" || url.username || url.password || url.hash) return null;
    if (url.origin === "https://cravatar.cn" && /^\/avatar\/[a-f0-9]{32}$/.test(url.pathname))
      return url.origin + url.pathname + "?s=64&d=identicon";
    if (origins.has(url.origin) && /^\/api\/v1\/guest\/avatar\/[a-f0-9]{32}\.webp$/.test(url.pathname))
      return url.origin + url.pathname;
  } catch { /* Invalid or relative image address. */ }
  return null;
}

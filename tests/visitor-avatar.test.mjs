import test from "node:test";
import assert from "node:assert/strict";
import { visitorAvatarURL } from "../lib/visitor-avatar.mjs";
import { cleanVisitorProfile } from "../lib/visitor-profile.mjs";

test("customer avatar accepts panel and email images only", () => {
  const origins = new Set(["https://board.example"]);
  const hash = "a".repeat(32);
  const path = "/api/v1/guest/avatar/" + hash + ".webp";
  const url = "https://board.example" + path;
  const profile = cleanVisitorProfile({custom:{avatar_url:url}});
  assert.equal(visitorAvatarURL(profile.custom.avatar_url, origins), url);
  assert.equal(visitorAvatarURL(url + "?token=secret", origins), url);
  const email = "https://cravatar.cn/avatar/" + hash + "?s=64&d=identicon";
  assert.equal(visitorAvatarURL(email, origins), email);
  for (const bad of [null, path, "https://evil.example"+path, "https://board.example/admin", "http://board.example"+path])
    assert.equal(visitorAvatarURL(bad, origins), null);
});

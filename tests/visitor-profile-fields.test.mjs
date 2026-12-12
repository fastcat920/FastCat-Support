import test from "node:test";
import assert from "node:assert/strict";
import { cleanVisitorProfile } from "../lib/visitor-profile.mjs";

test("visitor business fields preserve units, numeric zero and legacy profile data", () => {
  const profile = {
    os: "iOS", client_version: "3.6.2", plan_name: "基础套餐",
    plan_expired_at: "2027-01-01T00:00:00+08:00", traffic_used: "1 GB",
    traffic_total: "100 GB", traffic_reset_days_left: 0, wallet_balance: 0,
    commission_balance: "¥1.20", user_ip: "192.0.2.1",
    user_ip_region: "示例地区", user_ip_isp: "示例运营商",
    custom: { client_version: "old", other: true },
  };
  assert.deepEqual(cleanVisitorProfile(profile), profile);
  assert.throws(() => cleanVisitorProfile({ wallet_balance: {} }));
});

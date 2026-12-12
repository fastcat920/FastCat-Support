import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { runInNewContext } from "node:vm";

const source = readFileSync(new URL("../public/widget.js", import.meta.url), "utf8");
const entry = source.slice(source.indexOf("function showEntry()"), source.indexOf("function chat()"));
function fixture(visitor, ready = true) {
  let form, html, timeout;
  const requests = [];
  const input = {}, button = {};
  const ctx = {
    URL, location: { href:"https://example.test/widget" },
    hostWait:null, opening:false, session:null, autoFailed:false, hostReady:ready, hostVisitor:visitor,
    document: { documentElement:{lang:"zh"}, createElement:()=>({checkValidity(){return this.value.includes("@");}}) },
    root: {
      firstChild:{},
      querySelector:()=>form,
      set innerHTML(value) {
        html = value;
        form = value.includes("<form") ? {querySelector:s=>s==="#email"?input:button} : null;
      },
    },
    setTimeout:f=>{timeout=f;}, clearTimeout:()=>{},
    api:(path,method,data)=>new Promise((resolve,reject)=>requests.push({data,resolve,reject})),
    chat:()=>{html="chat";}, error:()=>{},
  };
  runInNewContext(entry,ctx);
  ctx.showEntry();
  return {ctx,requests,html:()=>html,expire:()=>timeout(),form:()=>form,input};
}
const visitor = {email:"guest@example.test",autoStart:true};
test("direct and embedded auto-start skip the form and coalesce appearance messages", async()=>{
  for (const ready of [true,false]) {
    const f = fixture(ready ? visitor : {}, ready);
    assert.doesNotMatch(f.html(), /<form|guest@/);
    f.ctx.hostReady = true;
    f.ctx.hostVisitor = visitor;
    f.ctx.showEntry();
    f.ctx.showEntry();
    assert.equal(f.requests.length,1);
    assert.equal(f.requests[0].data.email, visitor.email);
    assert.doesNotMatch(f.html(), /<form|guest@/);
    f.requests[0].resolve({id:"test"});
    await new Promise(setImmediate);
    assert.equal(f.html(),"chat");
  }
});
test("failed auto-start waits for user retry, preserving the email", async()=>{
  const f = fixture(visitor);
  f.requests[0].reject(Error("offline"));
  await new Promise(setImmediate);
  f.ctx.showEntry();
  assert.equal(f.requests.length,1);
  assert.equal(f.input.value,visitor.email);
  f.form().onsubmit({preventDefault(){}});
  assert.equal(f.requests.length,2);
});
test("manual, invalid email and silent parent retain the email form", ()=>{
  for(const visitor of [{},{email:"x@example.test"},{email:"bad",autoStart:true}]) {
    const f = fixture(visitor);
    assert.ok(f.form());
    assert.equal(f.requests.length,0);
  }
  const f = fixture({},false);
  f.expire();
  assert.ok(f.form());
});

test("avatar updates during start and profile sync are delivered in order", async () => {
  const f = fixture(visitor);
  const update = name => ({...visitor, profile:{custom:{avatar_url:"https://app.example.com/"+name}}});
  f.ctx.hostVisitor = update("first");
  f.requests[0].resolve({id:"chat"});
  await new Promise(setImmediate);
  assert.equal(f.requests[1].data.profile.custom.avatar_url, update("first").profile.custom.avatar_url);
  f.ctx.hostVisitor = update("next");
  await f.ctx.syncHostVisitor();
  assert.equal(f.requests.length,2);
  f.requests[1].resolve({});
  await new Promise(setImmediate);
  assert.equal(f.requests[2].data.id,"chat");
  assert.equal(f.requests[2].data.profile.custom.avatar_url, update("next").profile.custom.avatar_url);
  f.requests[2].resolve({});
  await new Promise(setImmediate);
  await f.ctx.syncHostVisitor();
  assert.equal(f.requests.length,3);
});

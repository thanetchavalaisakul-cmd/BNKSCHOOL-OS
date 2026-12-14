import test from "node:test";
import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import {runInNewContext} from "node:vm";
const html=readFileSync(new URL("../index.html",import.meta.url),"utf8");
const app=readFileSync(new URL("../app.js",import.meta.url),"utf8");
const inline=html.match(/<script>\s*\/\/ Independent of the module graph:([\s\S]*?)<\/script>/);
assert.ok(inline);
function harness(){
 const nodes={"bnk-startup-screen":{},"bnk-startup-message":{textContent:"loading"},"bnk-startup-retry":{hidden:true,addEventListener:(n,fn)=>click=fn}};
 let click,timeout,reloads=0;
 const handlers={};
 runInNewContext("// Independent of the module graph:"+inline[1],{document:{getElementById:id=>nodes[id]},window:{addEventListener:(n,fn)=>handlers[n]=fn},location:{reload:()=>reloads++},setTimeout:(fn,ms)=>{assert.equal(ms,12000);timeout=fn;}});
 return {nodes,handlers,timeout,click,readReloads:()=>reloads};
}
test("slow or failed module exposes a mobile retry without automatically reloading",()=>{
 const h=harness();h.timeout();assert.equal(h.nodes["bnk-startup-retry"].hidden,false);
 assert.equal(h.readReloads(),0);h.click();assert.equal(h.readReloads(),1);
 const e=harness();e.handlers.error({target:{id:"bnk-main-module"}});assert.equal(e.nodes["bnk-startup-retry"].hidden,false);
});
test("watchdog does not touch a rendered application or unrelated asset errors",()=>{
 const h=harness();h.handlers.error({target:{id:"some-image"}});assert.equal(h.nodes["bnk-startup-retry"].hidden,true);
 delete h.nodes["bnk-startup-screen"];h.timeout();h.handlers.unhandledrejection();assert.equal(h.nodes["bnk-startup-retry"].hidden,true);
});
test("startup avoids duplicate unconditional catalog fetch and handles rendering errors",()=>{
 const start=app.indexOf("async function bootstrapAppInner()"),end=app.indexOf("// Share the same in-flight boot operation",start);
 const source=app.slice(start,end);
 assert.match(source,/Promise\.all\(/);
 assert.match(source,/supabase\.auth\.getSession\(\)/);
 assert.match(source,/await renderDashboard\(\)/);
 assert.doesNotMatch(app,/await loadPublicData\(\);\s*await bootstrapApp\(\);\s*if \(state.user\)/);
 assert.match(app,/console\.error\("BNK startup:", error\)/);
 assert.match(html,/rel="modulepreload" href="\.\/app\.min\.js\?v=5\.12\.9\.820"/);
});

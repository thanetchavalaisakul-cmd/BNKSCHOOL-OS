import test from "node:test";
import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import {runInNewContext} from "node:vm";
const app=readFileSync(new URL("../app.js",import.meta.url),"utf8");
const sql=readFileSync(new URL("../supabase/migrations/20261214_leave_quota_monitoring_only.sql",import.meta.url),"utf8");
const first=app.indexOf("function leaveQuotaLimitForSemester("),last=app.indexOf("function leaveRequestsForView(",first);
const d=app.indexOf("function leaveQuotaThresholdText("),e=app.indexOf("function leaveRequestOrdinal(",d);
assert.ok(first>=0&&last>first&&d>=0&&e>d);
const state={user:{id:"teacher"},systemSettings:{leave_quota_term1_times:6,leave_quota_term1_days:22,leave_quota_term2_times:6,leave_quota_term2_days:22},leaveTypes:[{code:"sick",counts_against_quota:true},{code:"official_duty",counts_against_quota:false}],leaveRequests:[]};
const h=runInNewContext(app.slice(first,last)+app.slice(d,e)+"\n({leaveQuotaStats,leaveDonut,leaveQuotaThresholdText})",{state,escapeHtml:String});
const row=(overrides={})=>({requester_id:"teacher",academic_year:2569,semester:1,status:"approved",leave_type_code:"sick",leave_days:1,...overrides});
test("six approved counted requests stay green; seven and above turn red and show actual totals",()=>{
 for(const n of [0,5,6,7,12]){
  state.leaveRequests=Array.from({length:n},()=>row());
  const q=h.leaveQuotaStats("teacher",2569,1);
  const html=h.leaveDonut("ครั้ง",q.usedTimes,q.maxTimes,q.timesPct,"ครั้ง",q.remainingTimes);
  assert.equal(q.usedTimes,n);assert.equal(q.overTimes,Math.max(0,n-6));assert.equal(q.remainingTimes,Math.max(0,6-n));
  assert.ok(html.includes(n>6?"#dc2626":"#16a34a"));
  assert.equal(html.includes("ยังยื่นลาได้"),n>6);
  if(n===7){assert.ok(html.includes("เกินเกณฑ์ 1 ครั้ง"));assert.ok(html.includes("117%"));}
 }
});
test("quota is separate by term, year, teacher and approved counted leave; pending remains separate",()=>{
 state.leaveRequests=[...Array.from({length:6},()=>row()),row({status:"pending_personnel"}),row({status:"rejected"}),row({semester:2}),row({academic_year:2570}),row({requester_id:"other"}),row({leave_type_code:"official_duty"})];
 const q=h.leaveQuotaStats("teacher",2569,1);
 assert.equal(q.usedTimes,6);assert.equal(q.pendingTimes,1);assert.equal(q.overTimes,0);
 assert.equal(h.leaveQuotaStats("teacher",2569,2).usedTimes,1);
});
test("days over 22 use red independently, including fractional days",()=>{
 state.leaveRequests=[row({leave_days:22.5})];const q=h.leaveQuotaStats("teacher",2569,1);
 assert.equal(q.overDays,0.5);assert.equal(q.overTimes,0);assert.ok(h.leaveDonut("วัน",q.usedDays,q.maxDays,q.daysPct,"วัน",q.remainingDays).includes("เกินเกณฑ์ 0.5 วัน"));
});
test("quota trigger retains valid term checks but never compares usage to a maximum",()=>{
 assert.match(sql,/CREATE OR REPLACE FUNCTION private\.enforce_leave_quota_transition\(\)/);
 assert.match(sql,/NEW\.academic_year IS NULL/);
 assert.match(sql,/NEW\.semester NOT IN \(1,2\)/);
 assert.match(sql,/RETURN NEW/);
 assert.doesNotMatch(sql,/Leave quota exceeded|v_used_times|v_used_days|v_max_times|v_max_days/);
 assert.doesNotMatch(sql,/UPDATE\s+public\.leave_requests|DROP TRIGGER/i);
});

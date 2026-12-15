import test from "node:test";
import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import {runInNewContext} from "node:vm";
const app=readFileSync(new URL("../app.js",import.meta.url),"utf8");
const migration=readFileSync(new URL("../supabase/migrations/20261215130000_independent_special_school_closed_days.sql",import.meta.url),"utf8");
const events=readFileSync(new URL("../modules/dashboard-events.js",import.meta.url),"utf8");
const source=app.slice(app.indexOf("function leaveDateIsWeekend"),app.indexOf("function leaveDayScheduleDateLabel"));
const state={schoolSpecialClosedDays:[{event_date:"2026-12-16",staff_closed:true},{event_date:"2026-12-17",staff_closed:false}]};
const fn=runInNewContext(source+"\n({leaveClosedDates,leaveDailyWorkingDays,leaveWorkingDates,leaveWorkingDays})",{state});
test("staff closure subtracts one weekday; student-only closure does not",()=>{
 const dates=Array.from(fn.leaveClosedDates("2026-12-14","2026-12-18"));
 assert.deepEqual(dates,["2026-12-16"]);
 assert.equal(fn.leaveDailyWorkingDays("2026-12-14","2026-12-18",[],{},"full_day",dates),4);
 assert.equal(fn.leaveDailyWorkingDays("2026-12-16","2026-12-16",[],{},"full_day",dates),0);
 assert.equal(fn.leaveDailyWorkingDays("2026-12-14","2026-12-18",[],{"2026-12-15":"morning"},"full_day",dates),3.5);
});
test("weekend reopening stays supported; closure takes precedence over manual weekend selection",()=>{
 assert.equal(fn.leaveWorkingDays("2026-12-18","2026-12-20","full_day",["2026-12-19"],[]),2);
 assert.equal(fn.leaveWorkingDays("2026-12-18","2026-12-20","full_day",["2026-12-19"],["2026-12-19"]),1);
});
test("closed-day management is separate from the academic calendar and admin-only",()=>{
 const admin=app.slice(app.indexOf("function academicCalendarSpecialClosedDaysWorkspaceHtml"),app.indexOf("function academicCalendarSpecialOpenDaysWorkspaceHtml"));
 assert.match(admin,/if\(!isSuperAdminUser\(\)\)return/);
 assert.match(admin,/school_special_closed_days/);
 assert.doesNotMatch(admin,/academic_calendar_day_overrides|academicCalendarCurrent\(/);
 assert.match(events,/academic-calendar-add-closed/);
 assert.match(events,/state\.schoolSpecialClosedDays/);
 assert.match(migration,/ENABLE ROW LEVEL SECURITY/);
 assert.match(migration,/private\.is_super_admin\(\)/);
 assert.match(migration,/school_special_open_closed_conflict/);
});
test("database preserves approved history, recomputes pending totals and excludes closed days",()=>{
 assert.match(migration,/OLD\.status IN \('approved','rejected','cancelled'\)/);
 assert.match(migration,/NEW\.excluded_closed_dates/);
 assert.match(migration,/AND NOT \(day_at::date=ANY\(NEW\.excluded_closed_dates\)\)/);
 assert.match(migration,/WHERE status IN \('draft','pending_personnel','pending_director'\)/);
 assert.match(migration,/status<>'approved' OR leave_days>0/);
 assert.match(migration,/official_attendance_finalize_check_in/);
 assert.match(migration,/sync_substitute_lessons_for_leave/);
});

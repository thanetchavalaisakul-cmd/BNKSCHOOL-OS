import test from "node:test";
import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
const app=readFileSync(new URL("../app.js",import.meta.url),"utf8");
const css=readFileSync(new URL("../styles.css",import.meta.url),"utf8");
const html=readFileSync(new URL("../index.html",import.meta.url),"utf8");
const forms=readFileSync(new URL("../modules/academic-forms.js",import.meta.url),"utf8");
const migration=readFileSync(new URL("../supabase/migrations/20261102_parent_name_occupation_column_repair.sql",import.meta.url),"utf8");

test("legacy parent names show only name and surname, not occupation",()=>{
 const head="function academicRegistryPersonNameOnly(value)";
 const a=app.indexOf(head),b=app.indexOf("async function academicCertificatePdfSigners(",a);
 assert.ok(a>0&&b>a);
 const clean=new Function(app.slice(a,b)+"return academicRegistryPersonNameOnly;")();
 for(const [raw,expected] of [
  ["นาย สมชาย ใจดี เกษตรกรรม","นาย สมชาย ใจดี"],
  ["นาง สุภา แก้วดี รับจ้าง","นาง สุภา แก้วดี"],
  ["นาง พรทิพย์ ดีงาม พนักงานรัฐวิสาหกิจ","นาง พรทิพย์ ดีงาม"],
  ["นาย เก่ง เกษตรธานี","นาย เก่ง เกษตรธานี"],
  ["นาง อรวรรณ ค้าขายทั่วไป","นาง อรวรรณ"],
  ["คุณ ทดสอบ อื่น ๆ","คุณ ทดสอบ"],
  ["นาง",""],["นาย",""],["",""]
 ])assert.equal(clean(raw),expected);
});
test("DMC import resolves actual headers and rejects shifted or ambiguous parent fields",()=>{
 const start=app.indexOf("function parseStudentWorksheet(ws)"),end=app.indexOf("function studentImportPreviewHtml(p)",start);
 const parse=new Function("XLSX","cleanExcelCell","parseStudentExcelDate",app.slice(start,end)+"return parseStudentWorksheet;")({utils:{sheet_to_json:ws=>ws}},v=>String(v??"").trim()||null,v=>v);
 const headers=["เลขประจำตัวประชาชน/เลข G","ระดับชั้น","ห้อง","เลขที่","เลขประจำตัวนักเรียน","คำนำหน้าชื่อ","ชื่อ","นามสกุล","วันเกิด","น้ำหนัก","ส่วนสูง","กลุ่มเลือด","ศาสนา","เชื้อชาติ","สัญชาติ","บ้านเลขที่","หมู่","ถนน/ซอย","ตำบล","อำเภอ","จังหวัด","คำนำหน้าชื่อผู้ปกครอง","ชื่อผู้ปกครอง","นามสกุลผู้ปกครอง","อาชีพของผู้ปกครอง","ความเกี่ยวข้องของผู้ปกครองกับนักเรียน","คำนำหน้าชื่อบิดา","ชื่อบิดา","นามสกุลบิดา","อาชีพของบิดา","คำนำหน้าชื่อมารดา","ชื่อมารดา","นามสกุลมารดา","อาชีพของมารดา","ความด้อยโอกาส","ยังไม่สามารถจำหน่ายได้ (3.1.8)"];
 const row=["G0001","ป.2","1",1,"001","เด็กหญิง","ทดสอบ","ตัวอย่าง","2019-01-01",20,120,"A","พุทธ","ไทย","ไทย","1","2","","ตำบลทดสอบ","อำเภอทดสอบ","เชียงใหม่","นาย","ผู้ดูแล","ตัวอย่าง","เกษตรกรรม","บิดา","นาย","สมชาย","ตัวอย่าง","เกษตรกรรม","นาง","สมหญิง","ตัวอย่าง","รับจ้าง","เด็กยากจน",""];
 const verify=([h,r])=>{const result=parse([h,r]);assert.deepEqual(result.errors,[]);assert.equal(result.rows[0].guardian_first_name,"ผู้ดูแล");assert.equal(result.rows[0].father_first_name,"สมชาย");assert.equal(result.rows[0].father_last_name,"ตัวอย่าง");assert.equal(result.rows[0].mother_first_name,"สมหญิง");assert.equal(result.rows[0].mother_occupation,"รับจ้าง");assert.equal(result.rows[0].province,"เชียงใหม่");};
 verify([headers,row]);
 const h=[...headers],r=[...row];h.splice(21,0,"คอลัมน์เพิ่มเติม");r.splice(21,0,"ไม่เกี่ยวข้อง");verify([h,r]);
 const movedH=[...headers],movedR=[...row];movedH.push(...movedH.splice(26,4));movedR.push(...movedR.splice(26,4));verify([movedH,movedR]);
 const missing=[...headers];missing.splice(23,1);assert.ok(parse([missing,row]).errors.length);
 const duplicate=[...headers,"ชื่อบิดา"];assert.ok(parse([duplicate,row]).errors.length);
 const shifted=[...row];shifted[27]="นาย";assert.ok(parse([headers,shifted]).errors.length);
 assert.match(forms,/academicRegistryPersonNameOnly\(existing\?\.guardian_name/);
});
test("private backup preserves original registry data before 609 exact row corrections",()=>{
 assert.match(migration,/CREATE TABLE IF NOT EXISTS private\.student_parent_columns_backup_20261102 AS/);
 assert.match(migration,/REVOKE ALL ON private\.student_parent_columns_backup_20261102 FROM PUBLIC,anon,authenticated/);
 assert.match(migration,/expected_count<>609/);
 assert.match(migration,/father_occupation=b\.father_last_name/);
 assert.match(migration,/mother_occupation=b\.mother_last_name/);
 assert.match(migration,/disadvantaged_status=b\.mother_occupation/);
 assert.doesNotMatch(migration,/UPDATE public\.academic_transfer_requests/);
});
test("old approved request snapshots remain intact, only rendered with normalized parent name",()=>{
 for(const name of ["r.father_name","r.mother_name","r.guardian_name","r.applicant_name"]){
  assert.ok(app.includes("academicRegistryPersonNameOnly("+name),name);
 }
 assert.match(app,/academicCertificateInfoCell\("บิดาชื่อ",escapeHtml\(academicRegistryPersonNameOnly/);
 assert.match(app,/academicCertificateInfoCell\("มารดาชื่อ",escapeHtml\(academicRegistryPersonNameOnly/);
});
test("certificate request PDF has three vertically contained signature panels",()=>{
 assert.match(css,/BNK 2026-11-02: keep certificate-request approval text/);
 assert.match(css,/\.cert-request-page \.cert-approval-grid\{/);
 assert.match(css,/\.cert-request-page \.cert-approval-box\{[^}]*display:flex!important/s);
 assert.match(css,/\.cert-request-page \.cert-approval-signature\{[^}]*margin:0!important/s);
 assert.match(css,/\.cert-request-page \.cert-sign-name,/);
 assert.match(html,/styles\.css\?v=5\.12\.9\.66/);
 assert.match(html,/app\.min\.js\?v=5\.12\.9\.\d+/);
});


test("recovery migration restricts private backups and preserves approved document metadata",()=>{
 const recovery=readFileSync(new URL("../supabase/migrations/20261214_parent_fields_recovery.sql",import.meta.url),"utf8");
 assert.match(recovery,/REVOKE ALL ON private\.student_parent_fields_backup_20261214 FROM PUBLIC,anon,authenticated/);
 assert.match(recovery,/verified_old_backup\)<>600/);
 assert.match(recovery,/Unintended certificate change/);
 assert.match(recovery,/CREATE TRIGGER trg_guard_displaced_parent_fields_20261214/);
 assert.match(app,/บิดาชื่อ \$\{escapeHtml\(academicRegistryPersonNameOnly\(r\.father_name\)/);
});

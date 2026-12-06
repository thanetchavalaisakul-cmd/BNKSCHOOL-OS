import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {electricityBangkokDate,electricityPaymentWindow,calculateElectricityBalance} from '../modules/electricity-arrears.js';
const nov={id:'nov',billing_month:'2026-11-01',due_date:'2026-12-05',status:'open'};
const dec={id:'dec',billing_month:'2026-12-01',due_date:'2027-01-05',status:'open'};
const jan={id:'jan',billing_month:'2027-01-01',due_date:'2027-02-05',status:'open'};
const bill={id:'a',period_id:'nov',status:'awaiting_payment',amount_due:320};
test('Bangkok midnight is the cutoff, independent of browser timezone',()=>{
 assert.equal(electricityBangkokDate(new Date('2026-12-05T16:59:59.999Z')),'2026-12-05');
 assert.equal(electricityBangkokDate(new Date('2026-12-05T17:00:00Z')),'2026-12-06');
 assert.deepEqual(electricityPaymentWindow([nov,dec],bill,'2026-12-05'),{period:nov,carried:false});
 assert.equal(electricityPaymentWindow([nov],bill,'2026-12-06'),null);
});
test('expired bill can only be paid in an open later billing period',()=>{
 assert.deepEqual(electricityPaymentWindow([nov,dec],bill,'2026-12-06'),{period:dec,carried:true});
 assert.equal(electricityPaymentWindow([nov,{...dec,status:'closed'}],bill,'2026-12-06'),null);
 assert.equal(electricityPaymentWindow([nov,{...dec,due_date:null}],bill,'2026-12-06'),null);
 assert.equal(electricityPaymentWindow([nov,jan],bill,'2026-12-06'),null);
 assert.deepEqual(electricityPaymentWindow([nov,dec,jan],bill,'2027-01-02'),{period:jan,carried:true});
 assert.equal(electricityPaymentWindow([nov,dec],bill,'2027-01-06'),null);
});
test('missing due date fails closed and paid, voided, pending review never payable',()=>{
 assert.equal(electricityPaymentWindow([{...nov,due_date:null},dec],bill,'2026-12-06'),null);
 for(const status of ['paid','voided','payment_submitted','reading_submitted','reading_rejected'])assert.equal(electricityPaymentWindow([nov,dec],{...bill,status},'2026-12-06'),null);
 assert.deepEqual(electricityPaymentWindow([nov,dec],{...bill,status:'payment_rejected'},'2026-12-06'),{period:dec,carried:true});
});
test('no duplicate balances and no changes to original invoices',()=>{
 const rows=[bill,{id:'b',period_id:'dec',status:'awaiting_payment',amount_due:450},{id:'c',period_id:'nov',status:'paid',amount_due:50}];
 const b=calculateElectricityBalance([nov,dec],rows,'dec');
 assert.deepEqual([b.priorOutstanding,b.currentOutstanding,b.totalOutstanding],[320,450,770]);
 assert.equal(bill.amount_due,320);
 assert.equal(calculateElectricityBalance([nov,dec],[{...bill,status:'paid'},rows[1]],'dec').totalOutstanding,450);
});
test('UI, RPC, upload policy and audit guards are wired',()=>{
 const app=readFileSync(new URL('../app.js',import.meta.url),'utf8');
 const sql=readFileSync(new URL('../supabase/migrations/20261206_electricity_payment_deadline.sql',import.meta.url),'utf8');
 for(const key of ['electricity_set_due_date','electricity_submit_carried_payment','el-edit-due-date','data-el-payment-period','electricityPaymentWindow','electricityBangkokDate'])assert.ok(app.includes(key),key);
 for(const key of ['Asia/Bangkok','FOR UPDATE','FOR SHARE','electricity_slip_payment_window','AS RESTRICTIVE','change_due_date','FROM PUBLIC,anon','electricity_can_upload_payment_slip','p_due_date IS NULL'])assert.ok(sql.includes(key),key);
});

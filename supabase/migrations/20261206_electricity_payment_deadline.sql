-- Payment windows use Bangkok calendar dates; historic invoice amounts and receipts remain unchanged.
ALTER TABLE public.electricity_action_audit DROP CONSTRAINT electricity_action_audit_action_check, DROP CONSTRAINT electricity_action_audit_entity_type_check;
ALTER TABLE public.electricity_action_audit ADD CONSTRAINT electricity_action_audit_action_check CHECK (action IN ('delete_meter','delete_bill','void_bill','payment_evidence_removed','change_due_date')), ADD CONSTRAINT electricity_action_audit_entity_type_check CHECK (entity_type IN ('meter','bill','payment_evidence','period'));

CREATE OR REPLACE FUNCTION private.electricity_payment_window_is_open(p_month date,p_due date,p_status text,p_today date)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
 SELECT coalesce(p_status='open' AND p_today BETWEEN p_month AND p_due,false);
$$;
REVOKE ALL ON FUNCTION private.electricity_payment_window_is_open(date,date,text,date) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.electricity_open_period(p_billing_month date,p_rate numeric,p_due_date date)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_id uuid; v_today date := (clock_timestamp() AT TIME ZONE 'Asia/Bangkok')::date;
BEGIN
 IF (SELECT auth.uid()) IS NULL OR NOT coalesce((SELECT private.electricity_is_manager()),false) THEN RAISE EXCEPTION 'Not authorized'; END IF;
 IF p_billing_month IS NULL OR extract(day FROM p_billing_month)<>1 OR p_rate IS NULL OR p_rate<=0 OR p_rate>1000 THEN RAISE EXCEPTION 'Invalid billing period or rate'; END IF;
 IF p_due_date IS NULL OR p_due_date<greatest(p_billing_month,v_today) THEN RAISE EXCEPTION 'กรุณากำหนดวันชำระที่ไม่ย้อนหลังและไม่ก่อนรอบเดือน'; END IF;
 IF EXISTS(SELECT 1 FROM public.electricity_periods WHERE billing_month=p_billing_month) THEN RAISE EXCEPTION 'Billing period already exists; historic rate cannot be overwritten'; END IF;
 INSERT INTO public.electricity_periods(billing_month,unit_rate,due_date,created_by)
 VALUES(p_billing_month,round(p_rate,4),p_due_date,(SELECT auth.uid())) RETURNING id INTO v_id;
 RETURN v_id;
END;$$;

CREATE OR REPLACE FUNCTION public.electricity_set_due_date(p_period_id uuid,p_due_date date,p_reason text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v public.electricity_periods%ROWTYPE; v_today date := (clock_timestamp() AT TIME ZONE 'Asia/Bangkok')::date;
BEGIN
 IF (SELECT auth.uid()) IS NULL OR NOT coalesce((SELECT private.electricity_is_manager()),false) THEN RAISE EXCEPTION 'Not authorized'; END IF;
 IF length(btrim(coalesce(p_reason,'')))<3 THEN RAISE EXCEPTION 'กรุณาระบุเหตุผลอย่างน้อย 3 ตัวอักษร'; END IF;
 SELECT * INTO v FROM public.electricity_periods WHERE id=p_period_id FOR UPDATE;
 IF NOT FOUND OR v.status<>'open' THEN RAISE EXCEPTION 'รอบค่าไฟไม่เปิดใช้งาน'; END IF;
 IF v.due_date IS NOT NULL AND v.due_date<v_today THEN RAISE EXCEPTION 'รอบนี้หมดเขตแล้ว ไม่สามารถเปิดชำระย้อนหลัง'; END IF;
 IF p_due_date IS NULL OR p_due_date<greatest(v.billing_month,v_today) THEN RAISE EXCEPTION 'วันครบกำหนดไม่ถูกต้อง'; END IF;
 IF v.due_date IS NOT DISTINCT FROM p_due_date THEN RETURN; END IF;
 INSERT INTO public.electricity_action_audit(entity_type,entity_id,action,actor_id,reason,snapshot)
 VALUES('period',v.id,'change_due_date',(SELECT auth.uid()),left(btrim(p_reason),1000),jsonb_build_object('period',to_jsonb(v),'new_due_date',p_due_date));
 UPDATE public.electricity_periods SET due_date=p_due_date WHERE id=v.id;
END;$$;

CREATE OR REPLACE FUNCTION private.electricity_submit_payment_window(p_reading_id uuid,p_slip_path text,p_payment_period_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v public.electricity_readings%ROWTYPE; original public.electricity_periods%ROWTYPE; target public.electricity_periods%ROWTYPE; v_today date; v_note text;
BEGIN
 IF (SELECT auth.uid()) IS NULL OR NOT coalesce((SELECT private.is_active_user()),false) THEN RAISE EXCEPTION 'Not authorized'; END IF;
 SELECT * INTO v FROM public.electricity_readings WHERE id=p_reading_id FOR UPDATE;
 IF NOT FOUND OR v.status NOT IN ('awaiting_payment','payment_rejected') THEN RAISE EXCEPTION 'Payment submission not allowed at this stage'; END IF;
 IF NOT (coalesce((SELECT private.electricity_is_manager()),false) OR v.payer_user_id IS NOT DISTINCT FROM (SELECT auth.uid())) THEN RAISE EXCEPTION 'Not your payment'; END IF;
 SELECT * INTO original FROM public.electricity_periods WHERE id=v.period_id FOR SHARE;
 IF p_payment_period_id IS NULL THEN target:=original;
 ELSE
   SELECT * INTO target FROM public.electricity_periods WHERE id=p_payment_period_id FOR SHARE;
   IF NOT FOUND THEN RAISE EXCEPTION 'ไม่พบรอบชำระยอดยกมา'; END IF;
 END IF;
 v_today:=(clock_timestamp() AT TIME ZONE 'Asia/Bangkok')::date;
 IF NOT private.electricity_payment_window_is_open(target.billing_month,target.due_date,target.status,v_today) THEN
   RAISE EXCEPTION 'ยังไม่ถึงกำหนดหรือหมดเขตชำระแล้ว กรุณารอรอบเดือนถัดไป';
 END IF;
 IF p_payment_period_id IS NOT NULL THEN
   IF original.due_date IS NULL OR original.due_date>=v_today OR target.billing_month<=original.billing_month THEN RAISE EXCEPTION 'รายการนี้ไม่ใช่ยอดยกมาที่หมดเขตแล้ว'; END IF;
   IF EXISTS(SELECT 1 FROM public.electricity_periods newer WHERE newer.billing_month>target.billing_month AND private.electricity_payment_window_is_open(newer.billing_month,newer.due_date,newer.status,v_today)) THEN RAISE EXCEPTION 'กรุณาใช้รอบชำระล่าสุด'; END IF;
 END IF;
 IF NOT EXISTS(SELECT 1 FROM public.electricity_settings s WHERE s.id=1 AND length(btrim(s.bank_name))>0 AND length(btrim(s.bank_account_no))>0 AND length(btrim(s.bank_account_name))>0) THEN RAISE EXCEPTION 'School bank account must be configured before payment submission'; END IF;
 IF p_slip_path IS NULL OR p_slip_path !~ ('^'||(SELECT auth.uid())::text||'/slip/'||v.id::text||'/'||target.id::text||'/[0-9a-f-]{36}\\.(jpg|png|webp)$') THEN RAISE EXCEPTION 'หลักฐานไม่ตรงกับบิลและรอบชำระ'; END IF;
 PERFORM private.electricity_check_uploaded(p_slip_path);
 IF EXISTS(SELECT 1 FROM public.electricity_readings r WHERE r.payment_slip_path=p_slip_path AND r.id<>v.id) THEN RAISE EXCEPTION 'หลักฐานถูกใช้กับบิลอื่นแล้ว'; END IF;
 IF NOT private.electricity_payment_window_is_open(target.billing_month,target.due_date,target.status,(clock_timestamp() AT TIME ZONE 'Asia/Bangkok')::date) THEN RAISE EXCEPTION 'หมดเขตชำระแล้ว'; END IF;
 UPDATE public.electricity_readings SET payment_slip_path=p_slip_path,status='payment_submitted',review_note='',updated_at=now() WHERE id=p_reading_id;
 v_note:=CASE WHEN p_payment_period_id IS NULL THEN '' ELSE 'Carry-forward payment window: '||target.billing_month::text END;
 PERFORM private.electricity_log(p_reading_id,'payment_submitted',v_note);
END;$$;
REVOKE ALL ON FUNCTION private.electricity_submit_payment_window(uuid,text,uuid) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.electricity_submit_payment(p_reading_id uuid,p_slip_path text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
 PERFORM private.electricity_submit_payment_window(p_reading_id,p_slip_path,NULL);
END;$$;
CREATE OR REPLACE FUNCTION public.electricity_submit_carried_payment(p_reading_id uuid,p_payment_period_id uuid,p_slip_path text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
 IF p_payment_period_id IS NULL THEN RAISE EXCEPTION 'ต้องระบุรอบชำระยอดยกมา'; END IF;
 PERFORM private.electricity_submit_payment_window(p_reading_id,p_slip_path,p_payment_period_id);
END;$$;
REVOKE ALL ON FUNCTION public.electricity_open_period(date,numeric,date),public.electricity_set_due_date(uuid,date,text),public.electricity_submit_payment(uuid,text),public.electricity_submit_carried_payment(uuid,uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.electricity_open_period(date,numeric,date),public.electricity_set_due_date(uuid,date,text),public.electricity_submit_payment(uuid,text),public.electricity_submit_carried_payment(uuid,uuid,text) TO authenticated;

-- Enforce the same payment window when uploading a slip, not only when linking it to an invoice.
CREATE OR REPLACE FUNCTION private.electricity_can_upload_payment_slip(p_path text)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v public.electricity_readings%ROWTYPE; original public.electricity_periods%ROWTYPE; target public.electricity_periods%ROWTYPE; v_today date:=(statement_timestamp() AT TIME ZONE 'Asia/Bangkok')::date;
BEGIN
 IF (SELECT auth.uid()) IS NULL OR NOT coalesce((SELECT private.is_active_user()),false) OR p_path IS NULL OR p_path !~ ('^'||(SELECT auth.uid())::text||'/slip/[0-9a-f-]{36}/[0-9a-f-]{36}/[0-9a-f-]{36}\\.(jpg|png|webp)$') THEN RETURN false; END IF;
 BEGIN
 SELECT * INTO v FROM public.electricity_readings WHERE id=split_part(p_path,'/',3)::uuid;
 IF NOT FOUND OR v.status NOT IN ('awaiting_payment','payment_rejected') OR NOT (coalesce((SELECT private.electricity_is_manager()),false) OR v.payer_user_id IS NOT DISTINCT FROM (SELECT auth.uid())) THEN RETURN false; END IF;
 SELECT * INTO original FROM public.electricity_periods WHERE id=v.period_id;
 SELECT * INTO target FROM public.electricity_periods WHERE id=split_part(p_path,'/',4)::uuid;
 IF NOT FOUND OR NOT private.electricity_payment_window_is_open(target.billing_month,target.due_date,target.status,v_today) THEN RETURN false; END IF;
 IF target.id=original.id THEN RETURN true; END IF;
 RETURN coalesce(original.due_date<v_today AND target.billing_month>original.billing_month AND NOT EXISTS(SELECT 1 FROM public.electricity_periods newer WHERE newer.billing_month>target.billing_month AND private.electricity_payment_window_is_open(newer.billing_month,newer.due_date,newer.status,v_today)),false);
 EXCEPTION WHEN invalid_text_representation THEN RETURN false;
 END;
END;$$;
REVOKE ALL ON FUNCTION private.electricity_can_upload_payment_slip(text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION private.electricity_can_upload_payment_slip(text) TO authenticated;
CREATE POLICY electricity_slip_payment_window ON storage.objects AS RESTRICTIVE FOR INSERT TO authenticated WITH CHECK (bucket_id <> 'electricity-evidence' OR split_part(name,'/',2)<>'slip' OR (SELECT private.electricity_can_upload_payment_slip(name)));

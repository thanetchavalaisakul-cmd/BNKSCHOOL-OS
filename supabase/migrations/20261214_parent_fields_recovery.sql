-- Correct the one-column right displacement introduced by a later DMC import.
-- Preserve the original parent fields and affected request snapshots in private tables.
CREATE TABLE private.student_parent_fields_backup_20261214 AS
SELECT s.id,s.guardian_prefix,s.guardian_first_name,s.guardian_last_name,s.guardian_occupation,s.guardian_relationship,
 s.father_prefix,s.father_first_name,s.father_last_name,s.father_occupation,
 s.mother_prefix,s.mother_first_name,s.mother_last_name,s.mother_occupation,s.disadvantaged_status,s.updated_at,s.updated_by,
 b.id IS NOT NULL AS verified_old_backup
FROM public.students s LEFT JOIN private.student_parent_columns_backup_20261102 b ON b.id=s.id
WHERE s.father_first_name IN ('นาย','นาง','นางสาว','เด็กชาย','เด็กหญิง')
 AND s.mother_first_name IN ('นาย','นาง','นางสาว','เด็กชาย','เด็กหญิง')
 AND s.guardian_first_name IN ('นาย','นาง','นางสาว','เด็กชาย','เด็กหญิง')
 AND (
 (b.id IS NOT NULL AND ROW(s.father_first_name,s.father_last_name,s.father_occupation,s.mother_prefix,s.mother_first_name,s.mother_last_name,s.mother_occupation,s.disadvantaged_status,s.guardian_last_name,s.guardian_occupation,s.guardian_relationship,s.father_prefix)
 IS NOT DISTINCT FROM ROW(b.guardian_relationship,b.father_prefix,b.father_first_name,b.father_last_name,b.father_occupation,b.mother_prefix,b.mother_first_name,b.mother_last_name,b.guardian_prefix,b.guardian_first_name,b.guardian_last_name,b.guardian_occupation))
 OR (b.id IS NULL AND s.guardian_prefix IN ('เชียงใหม่','เชียงราย','แม่ฮ่องสอน')
 AND s.father_prefix IN ('บิดา','มารดา','ผู้ปกครอง','ยาย','ป้า','น้า','ลุง','ย่า','ตา','อา','ปู่','พี่','ญาติ'))
 );
ALTER TABLE private.student_parent_fields_backup_20261214 ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.student_parent_fields_backup_20261214 FROM PUBLIC,anon,authenticated;
CREATE TABLE private.academic_parent_snapshot_backup_20261214 AS
SELECT 'certificate'::text AS kind,r.id,to_jsonb(r) AS original_snapshot
 FROM public.academic_certificate_requests r JOIN private.student_parent_fields_backup_20261214 b ON r.student_id=b.id
 WHERE r.father_name IS NOT DISTINCT FROM nullif(btrim(concat_ws(' ',b.father_prefix,b.father_first_name,b.father_last_name)),'')
 AND r.mother_name IS NOT DISTINCT FROM nullif(btrim(concat_ws(' ',b.mother_prefix,b.mother_first_name,b.mother_last_name)),'')
UNION ALL
SELECT 'transfer',r.id,to_jsonb(r)
 FROM public.academic_transfer_requests r JOIN private.student_parent_fields_backup_20261214 b ON r.student_id=b.id
 WHERE r.status='draft'
 AND r.father_name IS NOT DISTINCT FROM nullif(btrim(concat_ws(' ',b.father_prefix,b.father_first_name,b.father_last_name)),'')
 AND r.mother_name IS NOT DISTINCT FROM nullif(btrim(concat_ws(' ',b.mother_prefix,b.mother_first_name,b.mother_last_name)),'');
ALTER TABLE private.academic_parent_snapshot_backup_20261214 ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.academic_parent_snapshot_backup_20261214 FROM PUBLIC,anon,authenticated;
DO $repair$
DECLARE n integer;
BEGIN
 IF (SELECT count(*) FROM private.student_parent_fields_backup_20261214)<>608
 OR (SELECT count(*) FROM private.student_parent_fields_backup_20261214 WHERE verified_old_backup)<>600
 OR (SELECT count(*) FROM private.academic_parent_snapshot_backup_20261214 WHERE kind='certificate')<>2
 OR (SELECT count(*) FROM private.academic_parent_snapshot_backup_20261214 WHERE kind='transfer')<>1 THEN
 RAISE EXCEPTION 'Source rows changed; review required before recovery';
 END IF;
 UPDATE public.students s SET
 guardian_prefix=b.guardian_first_name,guardian_first_name=b.guardian_last_name,guardian_last_name=b.guardian_occupation,
 guardian_occupation=b.guardian_relationship,guardian_relationship=b.father_prefix,
 father_prefix=b.father_first_name,father_first_name=b.father_last_name,father_last_name=b.father_occupation,father_occupation=b.mother_prefix,
 mother_prefix=b.mother_first_name,mother_first_name=b.mother_last_name,mother_last_name=b.mother_occupation,mother_occupation=b.disadvantaged_status,
 disadvantaged_status=CASE WHEN b.verified_old_backup THEN old.mother_occupation ELSE NULL END
 FROM private.student_parent_fields_backup_20261214 b LEFT JOIN private.student_parent_columns_backup_20261102 old ON old.id=b.id
 WHERE s.id=b.id AND s.updated_at IS NOT DISTINCT FROM b.updated_at;
 GET DIAGNOSTICS n=ROW_COUNT;
 IF n<>608 THEN RAISE EXCEPTION 'Expected 608 student updates, got %',n; END IF;
 UPDATE public.academic_certificate_requests r SET
 father_name=CASE WHEN nullif(btrim(concat_ws(' ',s.father_first_name,s.father_last_name)),'') IS NOT NULL THEN nullif(btrim(concat_ws(' ',s.father_prefix,s.father_first_name,s.father_last_name)),'') END,
 mother_name=CASE WHEN nullif(btrim(concat_ws(' ',s.mother_first_name,s.mother_last_name)),'') IS NOT NULL THEN nullif(btrim(concat_ws(' ',s.mother_prefix,s.mother_first_name,s.mother_last_name)),'') END
 FROM private.academic_parent_snapshot_backup_20261214 a,public.students s
 WHERE a.kind='certificate' AND a.id=r.id AND s.id=r.student_id AND to_jsonb(r)=a.original_snapshot;
 GET DIAGNOSTICS n=ROW_COUNT;
 IF n<>2 THEN RAISE EXCEPTION 'Expected 2 certificate corrections, got %',n; END IF;
 UPDATE public.academic_transfer_requests r SET
 father_name=CASE WHEN nullif(btrim(concat_ws(' ',s.father_first_name,s.father_last_name)),'') IS NOT NULL THEN nullif(btrim(concat_ws(' ',s.father_prefix,s.father_first_name,s.father_last_name)),'') END,
 mother_name=CASE WHEN nullif(btrim(concat_ws(' ',s.mother_first_name,s.mother_last_name)),'') IS NOT NULL THEN nullif(btrim(concat_ws(' ',s.mother_prefix,s.mother_first_name,s.mother_last_name)),'') END,
 guardian_name=CASE WHEN r.guardian_name IS NOT DISTINCT FROM nullif(btrim(concat_ws(' ',b.guardian_prefix,b.guardian_first_name,b.guardian_last_name)),'') THEN nullif(btrim(concat_ws(' ',s.guardian_prefix,s.guardian_first_name,s.guardian_last_name)),'') ELSE r.guardian_name END
 FROM private.academic_parent_snapshot_backup_20261214 a,public.students s,private.student_parent_fields_backup_20261214 b
 WHERE a.kind='transfer' AND a.id=r.id AND s.id=r.student_id AND b.id=s.id AND to_jsonb(r)=a.original_snapshot;
 GET DIAGNOSTICS n=ROW_COUNT;
 IF n<>1 THEN RAISE EXCEPTION 'Expected 1 transfer correction, got %',n; END IF;
 IF EXISTS(SELECT 1 FROM public.academic_certificate_requests r JOIN private.academic_parent_snapshot_backup_20261214 a ON a.kind='certificate' AND a.id=r.id
 WHERE (to_jsonb(r)-ARRAY['father_name','mother_name','updated_at']) IS DISTINCT FROM (a.original_snapshot-ARRAY['father_name','mother_name','updated_at']))
 THEN RAISE EXCEPTION 'Unintended certificate change'; END IF;
END $repair$;
-- Reject the specific displaced parent pattern even if an old cached frontend sends it.
CREATE FUNCTION private.guard_displaced_parent_fields_20261214() RETURNS trigger
 LANGUAGE plpgsql SET search_path TO '' AS $guard$
BEGIN
 IF NEW.guardian_first_name IN ('นาย','นาง','นางสาว','เด็กชาย','เด็กหญิง')
 AND NEW.father_first_name IN ('นาย','นาง','นางสาว','เด็กชาย','เด็กหญิง')
 AND NEW.mother_first_name IN ('นาย','นาง','นางสาว','เด็กชาย','เด็กหญิง')
 THEN RAISE EXCEPTION 'ข้อมูลผู้ปกครองเลื่อนคอลัมน์ กรุณาตรวจหัวตาราง DMC ก่อนนำเข้า'; END IF;
 RETURN NEW;
END $guard$;
REVOKE ALL ON FUNCTION private.guard_displaced_parent_fields_20261214() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER trg_guard_displaced_parent_fields_20261214 BEFORE INSERT OR UPDATE OF guardian_first_name,father_first_name,mother_first_name ON public.students FOR EACH ROW EXECUTE FUNCTION private.guard_displaced_parent_fields_20261214();

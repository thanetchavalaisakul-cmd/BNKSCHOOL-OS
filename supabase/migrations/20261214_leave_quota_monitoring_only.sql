-- Leave thresholds are monitoring criteria, not authorization limits.
-- Keep the existing trigger and period validation; do not modify approvals, signatures or records.
CREATE OR REPLACE FUNCTION private.enforce_leave_quota_transition()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE v_counts boolean;
BEGIN
  IF NEW.status NOT IN ('pending_personnel','pending_director','approved') OR OLD.status=NEW.status THEN RETURN NEW; END IF;
  SELECT lt.counts_against_quota INTO v_counts FROM public.leave_types lt WHERE lt.code=NEW.leave_type_code;
  IF NOT coalesce(v_counts,false) THEN RETURN NEW; END IF;
  IF NEW.academic_year IS NULL OR NEW.semester IS NULL OR NEW.semester NOT IN (1,2) THEN
    RAISE EXCEPTION 'Academic year and semester are required for leave quota tracking';
  END IF;
  -- Over-threshold requests follow the same approval workflow as all other requests.
  RETURN NEW;
END;
$function$;

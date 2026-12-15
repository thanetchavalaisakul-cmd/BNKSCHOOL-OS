-- Independent school closures. No writes to academic calendars or approved leave history.
CREATE TABLE public.school_special_closed_days (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 academic_year integer NOT NULL,
 semester smallint NOT NULL CHECK (semester IN (1,2)),
 event_date date NOT NULL UNIQUE,
 title text NOT NULL CHECK(length(btrim(title)) BETWEEN 1 AND 180),
 staff_closed boolean NOT NULL DEFAULT true,
 note text,
 created_at timestamptz NOT NULL DEFAULT now(),
 updated_at timestamptz NOT NULL DEFAULT now(),
 created_by uuid NOT NULL REFERENCES public.profiles(id),
 updated_by uuid REFERENCES public.profiles(id)
);
ALTER TABLE public.school_special_closed_days ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.school_special_closed_days FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.school_special_closed_days TO authenticated;
GRANT ALL ON public.school_special_closed_days TO service_role;
CREATE POLICY school_special_closed_select ON public.school_special_closed_days FOR SELECT TO authenticated USING ((SELECT private.is_active_user()));
CREATE POLICY school_special_closed_admin_insert ON public.school_special_closed_days FOR INSERT TO authenticated WITH CHECK ((SELECT private.is_active_user()) AND (SELECT private.is_super_admin()) AND created_by=(SELECT auth.uid()));
CREATE POLICY school_special_closed_admin_update ON public.school_special_closed_days FOR UPDATE TO authenticated USING ((SELECT private.is_active_user()) AND (SELECT private.is_super_admin())) WITH CHECK ((SELECT private.is_active_user()) AND (SELECT private.is_super_admin()));
CREATE POLICY school_special_closed_admin_delete ON public.school_special_closed_days FOR DELETE TO authenticated USING ((SELECT private.is_active_user()) AND (SELECT private.is_super_admin()));

CREATE OR REPLACE FUNCTION private.guard_special_school_day_conflict()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
  PERFORM pg_catalog.pg_advisory_xact_lock(176421, (NEW.event_date-DATE '2000-01-01')::integer);
  IF TG_TABLE_NAME='school_special_closed_days' THEN
    IF EXISTS(SELECT 1 FROM public.school_special_open_days WHERE event_date=NEW.event_date) THEN
      RAISE EXCEPTION 'วันที่นี้ถูกกำหนดเป็นวันเปิดเรียนพิเศษแล้ว';
    END IF;
    NEW.updated_at:=now();
    IF TG_OP='UPDATE' THEN NEW.created_by:=OLD.created_by; NEW.created_at:=OLD.created_at; END IF;
    NEW.updated_by:=auth.uid();
  ELSE
    IF EXISTS(SELECT 1 FROM public.school_special_closed_days WHERE event_date=NEW.event_date) THEN
      RAISE EXCEPTION 'วันที่นี้ถูกกำหนดเป็นวันปิดเรียนพิเศษแล้ว';
    END IF;
  END IF;
  RETURN NEW;
END; $$;
REVOKE EXECUTE ON FUNCTION private.guard_special_school_day_conflict() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER school_special_closed_guard BEFORE INSERT OR UPDATE ON public.school_special_closed_days FOR EACH ROW EXECUTE FUNCTION private.guard_special_school_day_conflict();
CREATE TRIGGER school_special_open_closed_conflict BEFORE INSERT OR UPDATE ON public.school_special_open_days FOR EACH ROW EXECUTE FUNCTION private.guard_special_school_day_conflict();

ALTER TABLE public.leave_requests ADD COLUMN excluded_closed_dates date[] NOT NULL DEFAULT '{}'::date[];
-- Existing pending requests reduced to zero remain reviewable, but cannot be submitted/approved.
ALTER TABLE public.leave_requests DROP CONSTRAINT leave_requests_days_check;
ALTER TABLE public.leave_requests ADD CONSTRAINT leave_requests_days_check CHECK (leave_days>=0 AND (status<>'approved' OR leave_days>0));

CREATE OR REPLACE FUNCTION private.apply_leave_working_day_total()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE
  v_entry record;
  v_date date;
  v_session text;
  v_effective_weekend_dates date[];
  v_special_weekend_dates date[];
BEGIN
  -- Preserve immutable approved/rejected/cancelled leave totals and closure snapshots.
  IF TG_OP='UPDATE' AND OLD.status IN ('approved','rejected','cancelled') THEN
    NEW.leave_days:=OLD.leave_days;
    NEW.excluded_closed_dates:=OLD.excluded_closed_dates;
    RETURN NEW;
  END IF;
  NEW.excluded_closed_dates:=ARRAY(SELECT event_date FROM public.school_special_closed_days
    WHERE staff_closed AND event_date BETWEEN NEW.start_date AND NEW.end_date ORDER BY event_date);
  -- Backward compatibility: older clients still write weekend_working_dates directly.
  IF TG_OP = 'INSERT' THEN
    NEW.manual_weekend_working_dates := coalesce(
      NEW.manual_weekend_working_dates,
      NEW.weekend_working_dates,
      '{}'::date[]
    );
  ELSIF NEW.manual_weekend_working_dates IS NOT DISTINCT FROM OLD.manual_weekend_working_dates
        AND NEW.weekend_working_dates IS DISTINCT FROM OLD.weekend_working_dates THEN
    NEW.manual_weekend_working_dates := coalesce(NEW.weekend_working_dates, '{}'::date[]);
  END IF;

  NEW.manual_weekend_working_dates := ARRAY(
    SELECT DISTINCT selected_date
    FROM unnest(coalesce(NEW.manual_weekend_working_dates, '{}'::date[])) AS selected(selected_date)
    WHERE selected_date IS NOT NULL
    ORDER BY selected_date
  );

  IF EXISTS (
    SELECT 1
    FROM unnest(NEW.manual_weekend_working_dates) AS selected(selected_date)
    WHERE selected_date < NEW.start_date
       OR selected_date > NEW.end_date
       OR extract(isodow FROM selected_date) NOT IN (6,7)
  ) THEN
    RAISE EXCEPTION 'Weekend school-open dates must be Saturdays or Sundays within the leave date range';
  END IF;

  v_special_weekend_dates := private.school_special_open_weekend_dates(
    NEW.start_date, NEW.end_date, NEW.academic_year, NEW.semester
  );

  SELECT coalesce(array_agg(DISTINCT selected_date ORDER BY selected_date), '{}'::date[])
  INTO v_effective_weekend_dates
  FROM unnest(
    coalesce(NEW.manual_weekend_working_dates, '{}'::date[])
    || coalesce(v_special_weekend_dates, '{}'::date[])
  ) AS selected(selected_date)
  WHERE selected_date IS NOT NULL;

  -- Existing leave, preschool coverage and substitute workflows continue to use this effective list.
  NEW.weekend_working_dates := v_effective_weekend_dates;

  NEW.leave_session := coalesce(nullif(btrim(NEW.leave_session),''),'full_day');
  IF NEW.leave_session NOT IN ('full_day','morning','afternoon') THEN
    RAISE EXCEPTION 'Invalid leave session. Choose full_day, morning, or afternoon';
  END IF;

  IF NEW.daily_leave_sessions IS NULL OR jsonb_typeof(NEW.daily_leave_sessions)<>'object' THEN
    RAISE EXCEPTION 'Daily leave sessions must be a JSON object';
  END IF;

  FOR v_entry IN
    SELECT key,value FROM jsonb_each(NEW.daily_leave_sessions)
  LOOP
    IF v_entry.key !~ '^\d{4}-\d{2}-\d{2}$' THEN
      RAISE EXCEPTION 'Invalid daily leave date key: %',v_entry.key;
    END IF;

    BEGIN
      v_date := v_entry.key::date;
    EXCEPTION WHEN others THEN
      RAISE EXCEPTION 'Invalid daily leave date: %',v_entry.key;
    END;

    IF v_date < NEW.start_date
       OR v_date > NEW.end_date
       OR (
         extract(isodow FROM v_date) NOT BETWEEN 1 AND 5
         AND NOT (v_date=ANY(coalesce(v_effective_weekend_dates,'{}'::date[])))
       ) THEN
      RAISE EXCEPTION 'Daily leave date % is not a working date within the leave range',v_entry.key;
    END IF;

    IF jsonb_typeof(v_entry.value)<>'string' THEN
      RAISE EXCEPTION 'Daily leave session for % must be a string',v_entry.key;
    END IF;

    v_session := v_entry.value #>> '{}';
    IF v_session NOT IN ('full_day','morning','afternoon') THEN
      RAISE EXCEPTION 'Invalid daily leave session for %',v_entry.key;
    END IF;
  END LOOP;

  SELECT coalesce(sum(
    CASE
      WHEN private.leave_session_for_date(
        day_at::date,NEW.daily_leave_sessions,NEW.leave_session
      ) IN ('morning','afternoon') THEN 0.5::numeric
      ELSE 1.0::numeric
    END
  ),0::numeric)
  INTO NEW.leave_days
  FROM generate_series(
    NEW.start_date::timestamp,
    NEW.end_date::timestamp,
    interval '1 day'
  ) AS days(day_at)
  WHERE (extract(isodow FROM day_at) BETWEEN 1 AND 5
     OR day_at::date=ANY(coalesce(v_effective_weekend_dates,'{}'::date[])))
    AND NOT (day_at::date=ANY(NEW.excluded_closed_dates));

  IF NEW.leave_days<=0 THEN
    IF TG_OP='INSERT' THEN
      RAISE EXCEPTION 'ช่วงวันที่ลาไม่มีวันทำการ';
    ELSIF NEW.status IS DISTINCT FROM OLD.status AND NEW.status IN ('pending_personnel','pending_director','approved') THEN
      RAISE EXCEPTION 'ช่วงวันที่ลาไม่มีวันทำการ กรุณายกเลิกหรือแก้ไขใบลา';
    END IF;
  END IF;

  RETURN NEW;
END;
$function$
;
DROP TRIGGER leave_requests_zz_apply_working_day_total ON public.leave_requests;
CREATE TRIGGER leave_requests_zz_apply_working_day_total BEFORE INSERT OR UPDATE OF start_date,end_date,leave_session,weekend_working_dates,manual_weekend_working_dates,daily_leave_sessions,academic_year,semester,excluded_closed_dates,leave_days,status ON public.leave_requests FOR EACH ROW EXECUTE FUNCTION private.apply_leave_working_day_total();

CREATE OR REPLACE FUNCTION private.sync_substitute_lessons_for_leave(p_leave_request_id uuid, p_notify boolean DEFAULT true)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_leave public.leave_requests%rowtype;
  v_inserted integer := 0;
BEGIN
  SELECT * INTO v_leave
  FROM public.leave_requests
  WHERE id=p_leave_request_id
    AND status IN ('pending_personnel','pending_director','approved')
    AND affects_teaching_schedule=true;

  IF v_leave.id IS NULL THEN
    RETURN 0;
  END IF;

  INSERT INTO public.substitute_lessons(
    leave_request_id,leave_request_no,leave_date,academic_year,semester,stage_code,
    class_id,class_label,subject_id,subject_name,timetable_entry_id,period_no,start_time,end_time,
    absent_teacher_id,absent_teacher_name,status
  )
  SELECT
    v_leave.id,
    v_leave.request_no,
    gs.leave_date,
    v_leave.academic_year,
    v_leave.semester,
    c.stage_code,
    c.id,
    c.level_name || CASE WHEN nullif(btrim(c.room_name),'') IS NOT NULL THEN '/'||c.room_name ELSE '' END,
    s.id,
    s.subject_name,
    te.id,
    per.period_no,
    per.start_time,
    per.end_time,
    v_leave.requester_id,
    v_leave.requester_name,
    'unassigned'
  FROM (
    SELECT
      day_at::date AS leave_date,
      private.leave_session_for_date(
        day_at::date,v_leave.daily_leave_sessions,v_leave.leave_session
      ) AS leave_session,
      private.school_timetable_weekday(
        day_at::date,v_leave.academic_year,v_leave.semester
      ) AS timetable_weekday
    FROM generate_series(
      v_leave.start_date::timestamp,
      v_leave.end_date::timestamp,
      interval '1 day'
    ) AS days(day_at)
    WHERE (extract(isodow FROM day_at) BETWEEN 1 AND 5
       OR day_at::date=ANY(coalesce(v_leave.weekend_working_dates,'{}'::date[])))
       AND NOT EXISTS(SELECT 1 FROM public.school_special_closed_days c WHERE c.event_date=day_at::date)
  ) gs
  JOIN public.timetable_entries te
    ON te.weekday=gs.timetable_weekday
  JOIN public.timetable_profiles tp
    ON tp.id=te.timetable_id
   AND tp.status='published'
   AND te.weekday=ANY(tp.weekdays)
  JOIN public.school_classes c
    ON c.id=tp.class_id
   AND c.is_active=true
   AND c.academic_year=v_leave.academic_year::text
   AND c.semester=v_leave.semester
  JOIN public.teaching_assignments ta
    ON ta.id=te.assignment_id
   AND ta.teacher_id=v_leave.requester_id
   AND ta.is_active=true
  JOIN public.academic_subjects s
    ON s.id=ta.subject_id
  JOIN public.timetable_periods per
    ON per.id=te.period_id
   AND per.is_break=false
   AND (
     gs.leave_session='full_day'
     OR (gs.leave_session='morning' AND per.start_time < time '12:00')
     OR (gs.leave_session='afternoon' AND per.start_time >= time '12:00')
   )
  ON CONFLICT (leave_request_id,leave_date,timetable_entry_id) DO NOTHING;

  GET DIAGNOSTICS v_inserted = ROW_COUNT;

  IF p_notify AND v_inserted > 0 THEN
    INSERT INTO public.notifications(recipient_id,type,title,message,entity_type,entity_id,action_url)
    VALUES(
      v_leave.requester_id,
      'substitute_arrangement_required',
      'กรุณาจัดครูสอนแทน',
      'คำขอลา #'||v_leave.request_no::text||' มี '||
        (SELECT count(*)::text FROM public.substitute_lessons sl
         WHERE sl.leave_request_id=v_leave.id AND sl.status<>'cancelled')||
        ' คาบที่ต้องจัดครูสอนแทน สามารถจัดได้ทันทีโดยไม่ต้องรออนุมัติใบลา',
      'substitute_batch',v_leave.id,'/academic/substitute-teaching'
    );

    INSERT INTO public.notifications(recipient_id,type,title,message,entity_type,entity_id,action_url)
    SELECT
      recipients.id,
      'substitute_pending',
      'มีคาบสอนแทนรอจัด',
      v_leave.requester_name || ' ยื่นใบลาและมีคาบที่ต้องจัดครูสอนแทน',
      'substitute_batch',v_leave.id,'/academic/substitute-teaching'
    FROM (
      SELECT p.id
      FROM public.profiles p
      JOIN public.departments d ON d.id=p.department_id AND d.code='academic'
      WHERE p.role='department_head'
        AND p.account_status='active'
        AND p.deleted_at IS NULL
      UNION
      SELECT p.id
      FROM public.stage_heads sh
      JOIN public.profiles p ON p.id=sh.teacher_id
      WHERE sh.academic_year=v_leave.academic_year::text
        AND p.account_status='active'
        AND p.deleted_at IS NULL
        AND EXISTS(
          SELECT 1 FROM public.substitute_lessons sl
          WHERE sl.leave_request_id=v_leave.id
            AND sl.stage_code=sh.stage_code
            AND sl.status<>'cancelled'
        )
    ) recipients
    WHERE recipients.id<>v_leave.requester_id;
  END IF;

  RETURN v_inserted;
END;
$function$
;

CREATE OR REPLACE FUNCTION private.refresh_preschool_coverage_for_leave(p_leave_id uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_leave public.leave_requests%rowtype;
  v_room record;
  v_date date;
  v_day_session text;
  v_cover uuid;
  v_count integer := 0;
  v_active boolean;
BEGIN
  SELECT * INTO v_leave
  FROM public.leave_requests
  WHERE id=p_leave_id;

  IF NOT FOUND THEN
    RETURN 0;
  END IF;

  v_active := v_leave.status IN ('pending_personnel','pending_director','approved')
    AND v_leave.affects_teaching_schedule;

  -- Keep old documents as cancelled records instead of silently deleting signed history.
  UPDATE public.preschool_group_covers
  SET status='cancelled',updated_at=now()
  WHERE leave_request_id=p_leave_id;

  IF v_active THEN
    FOR v_room IN
      SELECT c.id,c.level_name,c.room_name
      FROM public.homeroom_teachers h
      JOIN public.school_classes c ON c.id=h.class_id
      WHERE h.teacher_id=v_leave.requester_id
        AND c.stage_code='early_childhood'
        AND c.is_active
        AND c.academic_year=v_leave.academic_year::text
        AND c.semester=v_leave.semester
    LOOP
      FOR v_date IN
        SELECT day_at::date
        FROM generate_series(
          v_leave.start_date::timestamp,
          v_leave.end_date::timestamp,
          interval '1 day'
        ) AS days(day_at)
        WHERE (extract(isodow FROM day_at) BETWEEN 1 AND 5
           OR day_at::date=ANY(coalesce(v_leave.weekend_working_dates,'{}'::date[])))
          AND NOT EXISTS(SELECT 1 FROM public.school_special_closed_days c WHERE c.event_date=day_at::date)
      LOOP
        v_day_session := private.leave_session_for_date(
          v_date,v_leave.daily_leave_sessions,v_leave.leave_session
        );

        INSERT INTO public.preschool_group_covers(
          leave_request_id,leave_date,class_id,academic_year,semester,
          leave_session,absent_teacher_id,absent_teacher_name,class_label,status
        )
        VALUES(
          v_leave.id,v_date,v_room.id,v_leave.academic_year,v_leave.semester,
          v_day_session,v_leave.requester_id,v_leave.requester_name,
          v_room.level_name||'/'||v_room.room_name,'active'
        )
        ON CONFLICT (leave_request_id,leave_date,class_id)
        DO UPDATE SET
          status='active',
          leave_session=excluded.leave_session,
          absent_teacher_name=excluded.absent_teacher_name,
          class_label=excluded.class_label,
          updated_at=now()
        RETURNING id INTO v_cover;

        -- Preserve historic acknowledgements, but hide staff removed from the current roster.
        UPDATE public.preschool_group_cover_members
        SET is_current_staff=false,updated_at=now()
        WHERE cover_id=v_cover;

        -- Include all active homeroom, subject and explicitly assigned preschool teachers.
        INSERT INTO public.preschool_group_cover_members(
          cover_id,teacher_id,teacher_name,is_available,is_current_staff
        )
        SELECT
          v_cover,
          p.id,
          coalesce(p.full_name,p.email,'ครูปฐมวัย'),
          NOT EXISTS(
            SELECT 1
            FROM public.leave_requests lr
            WHERE lr.requester_id=p.id
              AND lr.status IN ('pending_personnel','pending_director','approved')
              AND lr.start_date<=v_date
              AND lr.end_date>=v_date
              AND (
                extract(isodow FROM v_date) BETWEEN 1 AND 5
                OR v_date=ANY(coalesce(lr.weekend_working_dates,'{}'::date[]))
              )
              AND (
                private.leave_session_for_date(v_date,lr.daily_leave_sessions,lr.leave_session)='full_day'
                OR v_day_session='full_day'
                OR private.leave_session_for_date(v_date,lr.daily_leave_sessions,lr.leave_session)=v_day_session
              )
          ),
          true
        FROM public.profiles p
        WHERE p.account_status='active'
          AND p.deleted_at IS NULL
          AND p.role IN ('teacher','department_head')
          AND p.id<>v_leave.requester_id
          AND (
            EXISTS(
              SELECT 1
              FROM public.homeroom_teachers h
              JOIN public.school_classes c ON c.id=h.class_id
              WHERE h.teacher_id=p.id
                AND c.stage_code='early_childhood'
                AND c.is_active
                AND c.academic_year=v_leave.academic_year::text
                AND c.semester=v_leave.semester
            )
            OR EXISTS(
              SELECT 1
              FROM public.teaching_assignments a
              JOIN public.school_classes c ON c.id=a.class_id
              WHERE a.teacher_id=p.id
                AND a.is_active
                AND c.stage_code='early_childhood'
                AND c.is_active
                AND c.academic_year=v_leave.academic_year::text
                AND c.semester=v_leave.semester
            )
            OR EXISTS(
              SELECT 1
              FROM public.stage_heads sh
              WHERE sh.teacher_id=p.id
                AND sh.stage_code='early_childhood'
                AND sh.academic_year=v_leave.academic_year::text
            )
            OR EXISTS(
              SELECT 1
              FROM public.preschool_staff_roster roster
              WHERE roster.teacher_id=p.id
                AND roster.academic_year=v_leave.academic_year
                AND roster.semester=v_leave.semester
            )
          )
        ON CONFLICT(cover_id,teacher_id)
        DO UPDATE SET
          teacher_name=excluded.teacher_name,
          is_available=excluded.is_available,
          is_current_staff=true,
          updated_at=now();

        v_count := v_count + 1;
      END LOOP;
    END LOOP;
  END IF;

  -- Re-evaluate availability for this teacher across other preschool cover sheets on matching dates.
  UPDATE public.preschool_group_cover_members m
  SET is_available=calc.available,updated_at=now()
  FROM (
    SELECT
      member.id AS member_id,
      NOT EXISTS(
        SELECT 1
        FROM public.leave_requests lr
        WHERE lr.requester_id=member.teacher_id
          AND lr.status IN ('pending_personnel','pending_director','approved')
          AND g.leave_date BETWEEN lr.start_date AND lr.end_date
          AND (
            extract(isodow FROM g.leave_date) BETWEEN 1 AND 5
            OR g.leave_date=ANY(coalesce(lr.weekend_working_dates,'{}'::date[]))
          )
          AND (
            private.leave_session_for_date(g.leave_date,lr.daily_leave_sessions,lr.leave_session)='full_day'
            OR g.leave_session='full_day'
            OR private.leave_session_for_date(g.leave_date,lr.daily_leave_sessions,lr.leave_session)=g.leave_session
          )
      ) AS available
    FROM public.preschool_group_cover_members member
    JOIN public.preschool_group_covers g ON g.id=member.cover_id
    WHERE member.teacher_id=v_leave.requester_id
      AND g.status='active'
  ) calc
  WHERE m.id=calc.member_id;

  RETURN v_count;
END;
$function$
;

CREATE OR REPLACE FUNCTION private.official_attendance_finalize_check_in(p_latitude double precision, p_longitude double precision, p_accuracy_m double precision, p_method text, p_qr_generation integer DEFAULT NULL::integer, p_face_match_distance double precision DEFAULT NULL::double precision, p_face_liveness_score double precision DEFAULT NULL::double precision)
 RETURNS official_attendance_records
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 v_settings public.official_attendance_settings%rowtype;
 v_day public.official_attendance_day_settings%rowtype;
 v_now_local timestamp;v_date date;v_time time;v_open time;v_ontime time;v_close time;v_end time;
 v_is_open boolean;v_distance double precision;v_profile public.profiles%rowtype;v_position text;
 v_signature public.signatures%rowtype;v_record public.official_attendance_records%rowtype;v_mode text;
begin
 if not private.is_active_user() then raise exception 'บัญชีนี้ยังไม่พร้อมใช้งาน'; end if;
 if not private.is_operational_workflow_user(auth.uid()) then raise exception 'บัญชีผู้ดูแลระบบไม่ต้องลงเวลาปฏิบัติราชการ'; end if;
 if p_method not in ('gps','qr','face') then raise exception 'รูปแบบการลงเวลาไม่ถูกต้อง'; end if;
 if p_latitude is null or p_longitude is null or p_latitude not between -90 and 90 or p_longitude not between -180 and 180 then raise exception 'พิกัด GPS ไม่ถูกต้อง'; end if;
 if p_accuracy_m is not null and p_accuracy_m<0 then raise exception 'ค่าความแม่นยำ GPS ไม่ถูกต้อง'; end if;
 select * into v_settings from public.official_attendance_settings where id=1;
 if not found or not v_settings.enabled then raise exception 'ระบบลงเวลายังไม่เปิดใช้งาน'; end if;
 if v_settings.school_latitude is null or v_settings.school_longitude is null then raise exception 'ยังไม่ได้ตั้งค่าพิกัดโรงเรียน'; end if;
 v_now_local:=clock_timestamp() at time zone 'Asia/Bangkok';v_date:=v_now_local::date;v_time:=v_now_local::time;
 v_mode:=private.official_attendance_effective_mode(v_date);
 if v_mode<>p_method then raise exception 'วันนี้กำหนดให้ลงเวลาด้วยโหมด %',case v_mode when 'qr' then 'QR Code + GPS' when 'face' then 'ยืนยันใบหน้า + GPS' else 'GPS ปกติ' end; end if;
 if exists(select 1 from public.official_attendance_duty_records d where d.user_id=auth.uid() and d.duty_date=v_date) then raise exception 'วันนี้ฝ่ายบุคคลบันทึกว่าคุณไปราชการ/ปฏิบัติงานนอกสถานที่แล้ว จึงไม่ต้องลงเวลา'; end if;
 if v_settings.active_from is not null and v_date<v_settings.active_from then raise exception 'ยังไม่ถึงช่วงวันที่เปิดลงเวลา'; end if;
 if v_settings.active_to is not null and v_date>v_settings.active_to then raise exception 'พ้นช่วงวันที่เปิดลงเวลาแล้ว'; end if;
 select * into v_day from public.official_attendance_day_settings where attendance_date=v_date;
 if found then
   v_is_open:=v_day.is_open;v_open:=coalesce(v_day.checkin_open_time,v_settings.checkin_open_time);v_ontime:=coalesce(v_day.ontime_until,v_settings.ontime_until);v_close:=coalesce(v_day.checkin_close_time,v_settings.checkin_close_time);v_end:=coalesce(v_day.work_end_time,v_settings.work_end_time);
 else
   v_is_open:=private.official_attendance_weekday_enabled(v_date,v_settings);v_open:=v_settings.checkin_open_time;v_ontime:=v_settings.ontime_until;v_close:=v_settings.checkin_close_time;v_end:=v_settings.work_end_time;
 end if;
 if EXISTS(SELECT 1 FROM public.school_special_closed_days c WHERE c.event_date=v_date AND c.staff_closed) THEN
   raise exception 'วันนี้เป็นวันปิดปฏิบัติราชการกรณีพิเศษ';
 end if;
 if EXISTS(SELECT 1 FROM public.school_special_open_days o WHERE o.event_date=v_date) THEN
   v_is_open:=true;
 end if;
 if not v_is_open then raise exception 'วันนี้ปิดระบบลงเวลา'; end if;
 if v_time<v_open then raise exception 'ยังไม่ถึงเวลาเปิดลงเวลา (% น.)',to_char(v_open,'HH24:MI'); end if;
 if v_time>v_close then raise exception 'เลยเวลาปิดรับลงเวลาแล้ว (% น.)',to_char(v_close,'HH24:MI'); end if;
 if p_accuracy_m is not null and p_accuracy_m>v_settings.max_accuracy_m then raise exception 'GPS ยังไม่แม่นยำพอ (±% เมตร) กรุณาเปิดตำแหน่งแบบแม่นยำและลองใหม่',round(p_accuracy_m); end if;
 v_distance:=6371000*2*asin(sqrt(power(sin(radians((p_latitude-v_settings.school_latitude::double precision)/2)),2)+cos(radians(v_settings.school_latitude::double precision))*cos(radians(p_latitude))*power(sin(radians((p_longitude-v_settings.school_longitude::double precision)/2)),2)));
 if v_distance>v_settings.allowed_radius_m then raise exception 'อยู่นอกพื้นที่ลงเวลา (ห่างจุดโรงเรียนประมาณ % เมตร / กำหนดไม่เกิน % เมตร)',round(v_distance),v_settings.allowed_radius_m; end if;
 if exists(select 1 from public.official_attendance_records r where r.user_id=auth.uid() and r.attendance_date=v_date) then raise exception 'คุณลงเวลาของวันนี้แล้ว'; end if;
 select * into v_profile from public.profiles p where p.id=auth.uid() and p.account_status='active' and p.deleted_at is null;
 select pr.position_title into v_position from public.personnel_records pr where pr.user_id=auth.uid();
 select s.* into v_signature from public.signatures s where s.id=private.signature_preference_default_id(auth.uid()) and s.user_id=auth.uid();
 if not found then raise exception 'กรุณาตั้งค่าลายเซ็นของฉันก่อนลงเวลา'; end if;
 insert into public.official_attendance_records(
   user_id,attendance_date,checkin_at,latitude,longitude,accuracy_m,distance_m,status,
   person_name,person_role,position_title,signature_id,signature_bucket,signature_path,signature_label,
   ontime_until_snapshot,work_end_time_snapshot,checkin_method,qr_generation,face_match_distance,face_liveness_score
 ) values(
   auth.uid(),v_date,clock_timestamp(),p_latitude,p_longitude,p_accuracy_m,v_distance,
   case when v_time<=v_ontime then 'on_time' else 'late' end,
   coalesce(nullif(btrim(v_profile.full_name),''),v_profile.email,'-'),v_profile.role,
   coalesce(nullif(btrim(v_position),''),case when v_profile.role='director' then 'ผู้อำนวยการสถานศึกษา' when v_profile.role='department_head' then 'หัวหน้ากลุ่มงาน' else 'ครู' end),
   v_signature.id,v_signature.bucket_id,v_signature.storage_path,v_signature.label,v_ontime,v_end,
   p_method,p_qr_generation,p_face_match_distance,p_face_liveness_score
 ) returning * into v_record;
 return v_record;
end;
$function$
;

-- Refresh pending/draft totals only. Existing substitute documents are not cancelled
-- automatically: their signed records require the existing cancellation workflow.
CREATE OR REPLACE FUNCTION private.refresh_leave_for_school_closure()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE v_dates date[]; v_date date;
BEGIN
  IF TG_OP='INSERT' THEN v_dates:=ARRAY[NEW.event_date];
  ELSIF TG_OP='DELETE' THEN v_dates:=ARRAY[OLD.event_date];
  ELSE
    IF ROW(OLD.event_date,OLD.staff_closed) IS NOT DISTINCT FROM ROW(NEW.event_date,NEW.staff_closed) THEN RETURN NEW; END IF;
    v_dates:=ARRAY[OLD.event_date,NEW.event_date];
  END IF;
  FOR v_date IN SELECT DISTINCT unnest(v_dates) LOOP
    UPDATE public.leave_requests SET excluded_closed_dates=excluded_closed_dates
      WHERE status IN ('draft','pending_personnel','pending_director')
        AND v_date BETWEEN start_date AND end_date;
  END LOOP;
  IF TG_OP='DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END; $$;
REVOKE EXECUTE ON FUNCTION private.refresh_leave_for_school_closure() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER school_special_closed_refresh_leave AFTER INSERT OR UPDATE OR DELETE ON public.school_special_closed_days FOR EACH ROW EXECUTE FUNCTION private.refresh_leave_for_school_closure();

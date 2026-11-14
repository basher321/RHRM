-- 008_joining_release.sql  (specs/07_db_joining_release.md; numbered 008 because 007 is
-- 007_employee_background)
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- Part A: RLS hardening for every hr table with RLS, and hr.assert_rls_conventions().
-- Parts B-F: appointments, transfer orders, promotion orders and charge handovers, with
-- status transitions, maker-checker issuing and joining side effects (postings, status
-- and class rows).
--
-- History periods are '[)' (CLAUDE.md): on joining, the old posting gets
-- effective_to = joined_on, so its last day is the day before joining.
--
-- Trigger order on the order tables (BEFORE triggers fire in name order):
--   trg_10_order_no / trg_10_order_status -> trg_15_new_order -> trg_20_*_rules
--   -> trg_30_*_join.
--
-- RLS recursion: order-table policies call hr.can_see_employee, which reads
-- hr.employees; the employees policy incoming_order calls hr.has_incoming_order, which
-- is SECURITY DEFINER and reads the order tables as rakub_owner, where only owner_all
-- applies. No chain returns to where it started, and no policy reads its own table.

BEGIN;

-- =====================================================================================
-- Part A - RLS hardening
-- =====================================================================================

-- Every existing hr policy except owner_all now applies to rakub_app and rakub_report.
-- Every hr table with RLS gets owner_all if it lacks one (all 19 existing tables already
-- have it: FOR ALL TO rakub_owner USING (true) WITH CHECK (true)).
DO $$
DECLARE
  r record;
BEGIN
  FOR r IN
    SELECT p.tablename, p.policyname
      FROM pg_catalog.pg_policies p
     WHERE p.schemaname = 'hr' AND p.policyname <> 'owner_all'
     ORDER BY p.tablename, p.policyname
  LOOP
    EXECUTE format('ALTER POLICY %I ON hr.%I TO rakub_app, rakub_report', r.policyname, r.tablename);
  END LOOP;

  FOR r IN
    SELECT c.relname
      FROM pg_catalog.pg_class c
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'hr' AND c.relkind IN ('r', 'p') AND c.relrowsecurity
       AND NOT EXISTS (SELECT 1 FROM pg_catalog.pg_policy p
                        WHERE p.polrelid = c.oid AND p.polname = 'owner_all')
  LOOP
    EXECUTE format('CREATE POLICY owner_all ON hr.%I FOR ALL TO rakub_owner USING (true) WITH CHECK (true)',
                   r.relname);
  END LOOP;
END
$$;

-- The user_roles policies call these two helpers; rakub_report is now covered by them.
GRANT EXECUTE ON FUNCTION hr.holds_role(uuid, uuid)  TO rakub_report;
GRANT EXECUTE ON FUNCTION hr.user_home_office(uuid)  TO rakub_report;

-- Raises one error listing every hr table with RLS that is not FORCEd, lacks a correct
-- owner_all policy, or has a policy that applies to PUBLIC. Read-only (catalog only).
CREATE FUNCTION hr.assert_rls_conventions() RETURNS void
LANGUAGE plpgsql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_owner    oid := 'rakub_owner'::regrole;
  v_problems text;
BEGIN
  WITH t AS (
    SELECT c.oid, c.relname, c.relforcerowsecurity
      FROM pg_catalog.pg_class c
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'hr' AND c.relkind IN ('r', 'p') AND c.relrowsecurity
  ),
  problems AS (
    SELECT t.relname, 'RLS is not FORCEd' AS problem
      FROM t WHERE NOT t.relforcerowsecurity
    UNION ALL
    SELECT t.relname, 'no owner_all policy FOR ALL TO rakub_owner USING (true) WITH CHECK (true)'
      FROM t
     WHERE NOT EXISTS (
             SELECT 1 FROM pg_catalog.pg_policy p
              WHERE p.polrelid = t.oid
                AND p.polname = 'owner_all'
                AND p.polcmd = '*'
                AND p.polpermissive
                AND p.polroles = ARRAY[v_owner]
                AND pg_catalog.pg_get_expr(p.polqual, p.polrelid) = 'true'
                AND pg_catalog.pg_get_expr(p.polwithcheck, p.polrelid) = 'true')
    UNION ALL
    SELECT t.relname, format('policy %s applies to PUBLIC', p.polname)
      FROM t JOIN pg_catalog.pg_policy p ON p.polrelid = t.oid
     WHERE 0 = ANY (p.polroles)
  )
  SELECT string_agg(format('hr.%s: %s', relname, problem), '; ' ORDER BY relname, problem)
    INTO v_problems
    FROM problems;

  IF v_problems IS NOT NULL THEN
    RAISE EXCEPTION 'RLS conventions not met: %', v_problems
      USING ERRCODE = 'check_violation';
  END IF;
END
$$;

-- =====================================================================================
-- Part B - shared order rules
-- =====================================================================================

-- order_no from the office order sequence when not given.
CREATE FUNCTION hr.set_order_no() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
BEGIN
  IF NEW.order_no IS NULL THEN
    NEW.order_no := hr.next_number('office_order_no');
  END IF;
  RETURN NEW;
END
$$;

-- A new row starts as draft. On the three order tables it is created by the current
-- user and is not yet issued (otherwise maker-checker could be bypassed at insert).
CREATE FUNCTION hr.check_new_order() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_new jsonb := to_jsonb(NEW);
BEGIN
  IF NEW.status <> 'draft' THEN
    RAISE EXCEPTION 'A new row in % must start as draft (got %)', TG_TABLE_NAME, NEW.status
      USING ERRCODE = 'check_violation';
  END IF;
  IF TG_TABLE_NAME <> 'charge_handovers' THEN
    IF (v_new ->> 'created_by')::uuid IS DISTINCT FROM hr.current_user_id() THEN
      RAISE EXCEPTION 'created_by must be the current user'
        USING ERRCODE = 'check_violation';
    END IF;
    IF v_new ->> 'issued_by' IS NOT NULL OR v_new ->> 'issued_at' IS NOT NULL THEN
      RAISE EXCEPTION 'issued_by and issued_at are set only when the order is issued'
        USING ERRCODE = 'check_violation';
    END IF;
  ELSIF v_new ->> 'completed_at' IS NOT NULL THEN
    RAISE EXCEPTION 'completed_at is set only when the handover is completed'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

-- Status transitions, final statuses and issuing (maker-checker).
CREATE FUNCTION hr.check_order_status() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_old      jsonb := to_jsonb(OLD);
  v_new      jsonb := to_jsonb(NEW);
  v_me       uuid  := hr.current_user_id();
  v_allowed  text[];
  v_resource text;
BEGIN
  IF OLD.status IN ('joined', 'cancelled', 'stayed', 'lapsed', 'completed') THEN
    RAISE EXCEPTION '% % is %; it can no longer change', TG_TABLE_NAME, OLD.id, OLD.status
      USING ERRCODE = 'check_violation';
  END IF;

  IF TG_TABLE_NAME <> 'charge_handovers' THEN
    IF (v_new -> 'created_by') IS DISTINCT FROM (v_old -> 'created_by') THEN
      RAISE EXCEPTION 'created_by of % % cannot change', TG_TABLE_NAME, OLD.id
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT (OLD.status = 'draft' AND NEW.status = 'issued')
       AND ((v_new -> 'issued_by') IS DISTINCT FROM (v_old -> 'issued_by')
         OR (v_new -> 'issued_at') IS DISTINCT FROM (v_old -> 'issued_at')) THEN
      RAISE EXCEPTION 'issued_by and issued_at are set only when the order is issued'
        USING ERRCODE = 'check_violation';
    END IF;
  ELSIF NOT (OLD.status = 'draft' AND NEW.status = 'completed')
        AND (v_new -> 'completed_at') IS DISTINCT FROM (v_old -> 'completed_at') THEN
    RAISE EXCEPTION 'completed_at is set only when the handover is completed'
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status IS DISTINCT FROM OLD.status THEN
    v_allowed := CASE TG_TABLE_NAME
      WHEN 'appointments'     THEN ARRAY['draft>issued', 'draft>cancelled', 'issued>joined',
                                         'issued>cancelled', 'issued>lapsed']
      WHEN 'transfer_orders'  THEN ARRAY['draft>issued', 'draft>cancelled', 'issued>released',
                                         'issued>stayed', 'issued>cancelled', 'released>joined',
                                         'released>cancelled']
      WHEN 'promotion_orders' THEN ARRAY['draft>issued', 'draft>cancelled', 'issued>released',
                                         'issued>joined', 'issued>cancelled', 'released>joined',
                                         'released>cancelled']
      WHEN 'charge_handovers' THEN ARRAY['draft>completed', 'draft>cancelled']
    END;
    IF NOT ((OLD.status || '>' || NEW.status) = ANY (v_allowed)) THEN
      RAISE EXCEPTION 'Status of % % cannot change from % to %', TG_TABLE_NAME, OLD.id, OLD.status, NEW.status
        USING ERRCODE = 'check_violation';
    END IF;

    IF OLD.status = 'draft' AND NEW.status = 'issued' THEN
      v_resource := CASE TG_TABLE_NAME
                      WHEN 'appointments'    THEN 'service_events'
                      WHEN 'transfer_orders' THEN 'transfers'
                      ELSE 'promotions'
                    END;
      IF NOT hr.has_permission(v_resource, 'approve') THEN
        RAISE EXCEPTION 'Issuing % % needs approve permission on %', TG_TABLE_NAME, OLD.id, v_resource
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF v_me IS NOT DISTINCT FROM (v_new ->> 'created_by')::uuid THEN
        RAISE EXCEPTION 'The maker cannot issue their own order (% %)', TG_TABLE_NAME, OLD.id
          USING ERRCODE = 'check_violation';
      END IF;
      IF TG_TABLE_NAME = 'appointments' THEN
        -- An appointment has no employee yet: the checker must see the place of posting.
        IF NOT hr.can_see_office((v_new ->> 'office_id')::uuid) THEN
          RAISE EXCEPTION 'Issuing appointment % needs the place of posting in your scope', OLD.id
            USING ERRCODE = 'insufficient_privilege';
        END IF;
      ELSIF NOT hr.can_see_employee((v_new ->> 'employee_id')::uuid) THEN
        RAISE EXCEPTION 'Issuing % % needs the employee in your scope', TG_TABLE_NAME, OLD.id
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      NEW.issued_by := v_me;
      NEW.issued_at := now();
    ELSIF TG_TABLE_NAME = 'charge_handovers' AND NEW.status = 'completed' THEN
      NEW.completed_at := now();
    END IF;
  END IF;

  RETURN NEW;
END
$$;

-- At most one transfer or promotion order per employee in status issued or released.
-- Locks the employee row so two sessions cannot both pass. Called only from the
-- SECURITY DEFINER rule triggers below; no EXECUTE grant.
CREATE FUNCTION hr.check_one_open_order(p_employee_id uuid, p_kind text, p_order_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
BEGIN
  PERFORM 1 FROM hr.employees WHERE id = p_employee_id FOR UPDATE;
  IF EXISTS (SELECT 1 FROM hr.transfer_orders t
              WHERE t.employee_id = p_employee_id AND t.status IN ('issued', 'released')
                AND NOT (p_kind = 'transfer' AND t.id = p_order_id))
     OR EXISTS (SELECT 1 FROM hr.promotion_orders p
                 WHERE p.employee_id = p_employee_id AND p.status IN ('issued', 'released')
                   AND NOT (p_kind = 'promotion' AND p.id = p_order_id)) THEN
    RAISE EXCEPTION 'Employee % already has an open transfer or promotion order', p_employee_id
      USING ERRCODE = 'check_violation';
  END IF;
END
$$;

-- Post allowed at the office level (shared by the rule triggers).
CREATE FUNCTION hr.assert_post_allowed(p_post_id uuid, p_office_id uuid) RETURNS void
LANGUAGE plpgsql STABLE
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_level   text;
  v_allowed text[];
  v_post    text;
BEGIN
  SELECT o.office_level INTO v_level FROM hr.offices o WHERE o.id = p_office_id;
  SELECT p.allowed_office_levels, p.post_code INTO v_allowed, v_post FROM hr.posts p WHERE p.id = p_post_id;
  IF v_level IS NOT NULL AND v_allowed IS NOT NULL AND NOT (v_level = ANY (v_allowed)) THEN
    RAISE EXCEPTION 'Post % is not allowed at office level % (allowed: %)',
      v_post, v_level, array_to_string(v_allowed, ', ')
      USING ERRCODE = 'check_violation';
  END IF;
END
$$;

-- =====================================================================================
-- Part C - appointments (resource service_events)
-- =====================================================================================

CREATE TABLE hr.appointments (
  id                 uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  order_no           TEXT        NOT NULL UNIQUE,         -- the appointment number
  order_date         DATE        NOT NULL,
  candidate_name_en  TEXT        NOT NULL,
  candidate_name_bn  TEXT        NULL,
  father_name_en     TEXT        NOT NULL,
  address_text       TEXT        NOT NULL,
  office_id          uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  department_id      uuid        NULL REFERENCES hr.departments (id) ON DELETE RESTRICT,
  designation_id     uuid        NOT NULL REFERENCES hr.designations (id) ON DELETE RESTRICT,
  post_id            uuid        NOT NULL REFERENCES hr.posts (id) ON DELETE RESTRICT,
  class_id           uuid        NOT NULL REFERENCES hr.employee_classes (id) ON DELETE RESTRICT,
  join_by_date       DATE        NOT NULL,
  employee_id        uuid        NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  joined_on          DATE        NULL,
  status             TEXT        NOT NULL DEFAULT 'draft'
                       CHECK (status IN ('draft', 'issued', 'joined', 'cancelled', 'lapsed')),
  created_by         uuid        NOT NULL DEFAULT hr.current_user_id()
                       REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_by          uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_at          timestamptz NULL,
  letter_document_id uuid        NULL REFERENCES hr.documents (id) ON DELETE RESTRICT,
  cancel_reason      TEXT        NULL,
  comments           TEXT        NULL,
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX appointments_office_id_idx          ON hr.appointments (office_id);
CREATE INDEX appointments_department_id_idx      ON hr.appointments (department_id);
CREATE INDEX appointments_designation_id_idx     ON hr.appointments (designation_id);
CREATE INDEX appointments_post_id_idx            ON hr.appointments (post_id);
CREATE INDEX appointments_class_id_idx           ON hr.appointments (class_id);
CREATE INDEX appointments_employee_id_idx        ON hr.appointments (employee_id);
CREATE INDEX appointments_created_by_idx         ON hr.appointments (created_by);
CREATE INDEX appointments_issued_by_idx          ON hr.appointments (issued_by);
CREATE INDEX appointments_letter_document_id_idx ON hr.appointments (letter_document_id);
SELECT hr.attach_standard_triggers('hr.appointments');

CREATE FUNCTION hr.check_appointment_rules() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
BEGIN
  PERFORM hr.assert_post_allowed(NEW.post_id, NEW.office_id);
  RETURN NEW;
END
$$;

-- issued -> joined: first posting, 'employed' status and class rows from joined_on.
-- SECURITY DEFINER; checks the caller's edit permission and scope first.
CREATE FUNCTION hr.appointment_join() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_emp hr.employees%ROWTYPE;
BEGIN
  IF NOT hr.has_permission('service_events', 'edit') THEN
    RAISE EXCEPTION 'Joining appointment % needs edit permission on service_events', NEW.id
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NEW.employee_id IS NULL OR NEW.joined_on IS NULL THEN
    RAISE EXCEPTION 'Joining appointment % needs employee_id and joined_on', NEW.id
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT * INTO v_emp FROM hr.employees WHERE id = NEW.employee_id;
  IF NOT (hr.can_see_office(COALESCE(v_emp.current_office_id, v_emp.appointed_office_id))
          OR hr.can_see_office(NEW.office_id)) THEN
    RAISE EXCEPTION 'Joining appointment % needs the employee or the place of posting in your scope', NEW.id
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_emp.appointed_office_id IS DISTINCT FROM NEW.office_id THEN
    RAISE EXCEPTION 'The employee''s appointed office differs from the appointment''s place of posting'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.joined_on < NEW.order_date THEN
    RAISE EXCEPTION 'joined_on % is before the order date %', NEW.joined_on, NEW.order_date
      USING ERRCODE = 'check_violation';
  END IF;

  IF v_emp.joining_date IS DISTINCT FROM NEW.joined_on THEN
    UPDATE hr.employees SET joining_date = NEW.joined_on WHERE id = NEW.employee_id;
  END IF;
  INSERT INTO hr.employee_postings (employee_id, office_id, department_id, designation_id, post_id,
                                    source, order_no, order_date, effective_from)
  VALUES (NEW.employee_id, NEW.office_id, NEW.department_id, NEW.designation_id, NEW.post_id,
          'appointment', NEW.order_no, NEW.order_date, NEW.joined_on);
  INSERT INTO hr.employee_status_history (employee_id, status_id, order_no, effective_from)
  SELECT NEW.employee_id, s.id, NEW.order_no, NEW.joined_on
    FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  INSERT INTO hr.employee_class_history (employee_id, class_id, order_no, effective_from)
  VALUES (NEW.employee_id, NEW.class_id, NEW.order_no, NEW.joined_on);

  PERFORM hr.refresh_employee_current(current_date, NEW.employee_id);
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_10_order_no BEFORE INSERT ON hr.appointments
  FOR EACH ROW EXECUTE FUNCTION hr.set_order_no();
CREATE TRIGGER trg_10_order_status BEFORE UPDATE ON hr.appointments
  FOR EACH ROW EXECUTE FUNCTION hr.check_order_status();
CREATE TRIGGER trg_15_new_order BEFORE INSERT ON hr.appointments
  FOR EACH ROW EXECUTE FUNCTION hr.check_new_order();
CREATE TRIGGER trg_20_appointment_rules BEFORE INSERT OR UPDATE ON hr.appointments
  FOR EACH ROW EXECUTE FUNCTION hr.check_appointment_rules();
CREATE TRIGGER trg_30_appointment_join BEFORE UPDATE ON hr.appointments
  FOR EACH ROW WHEN (OLD.status = 'issued' AND NEW.status = 'joined')
  EXECUTE FUNCTION hr.appointment_join();

-- =====================================================================================
-- Part D - transfer orders (resource transfers)
-- =====================================================================================

CREATE TABLE hr.transfer_orders (
  id                  uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  order_no            TEXT        NOT NULL UNIQUE,
  order_date          DATE        NOT NULL,
  employee_id         uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  from_office_id      uuid        NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  from_post_id        uuid        NULL REFERENCES hr.posts (id) ON DELETE RESTRICT,
  from_designation_id uuid        NULL REFERENCES hr.designations (id) ON DELETE RESTRICT,
  to_office_id        uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  to_department_id    uuid        NULL REFERENCES hr.departments (id) ON DELETE RESTRICT,
  to_post_id          uuid        NOT NULL REFERENCES hr.posts (id) ON DELETE RESTRICT,
  to_designation_id   uuid        NULL REFERENCES hr.designations (id) ON DELETE RESTRICT,
  reason              TEXT        NULL,
  release_date        DATE        NULL,
  release_document_id uuid        NULL REFERENCES hr.documents (id) ON DELETE RESTRICT,
  joined_on           DATE        NULL,
  status              TEXT        NOT NULL DEFAULT 'draft'
                        CHECK (status IN ('draft', 'issued', 'released', 'joined', 'stayed', 'cancelled')),
  created_by          uuid        NOT NULL DEFAULT hr.current_user_id()
                        REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_by           uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_at           timestamptz NULL,
  letter_document_id  uuid        NULL REFERENCES hr.documents (id) ON DELETE RESTRICT,
  cancel_reason       TEXT        NULL,
  comments            TEXT        NULL,
  created_at          timestamptz NOT NULL DEFAULT now(),
  updated_at          timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT transfer_orders_release_date_ck
    CHECK (status NOT IN ('released', 'joined') OR release_date IS NOT NULL)
);
CREATE INDEX transfer_orders_employee_id_idx         ON hr.transfer_orders (employee_id);
CREATE UNIQUE INDEX transfer_orders_one_open_uq      ON hr.transfer_orders (employee_id)
  WHERE status IN ('issued', 'released');
CREATE INDEX transfer_orders_from_office_id_idx      ON hr.transfer_orders (from_office_id);
CREATE INDEX transfer_orders_from_post_id_idx        ON hr.transfer_orders (from_post_id);
CREATE INDEX transfer_orders_from_designation_id_idx ON hr.transfer_orders (from_designation_id);
CREATE INDEX transfer_orders_to_office_id_idx        ON hr.transfer_orders (to_office_id);
CREATE INDEX transfer_orders_to_department_id_idx    ON hr.transfer_orders (to_department_id);
CREATE INDEX transfer_orders_to_post_id_idx          ON hr.transfer_orders (to_post_id);
CREATE INDEX transfer_orders_to_designation_id_idx   ON hr.transfer_orders (to_designation_id);
CREATE INDEX transfer_orders_release_document_id_idx ON hr.transfer_orders (release_document_id);
CREATE INDEX transfer_orders_created_by_idx          ON hr.transfer_orders (created_by);
CREATE INDEX transfer_orders_issued_by_idx           ON hr.transfer_orders (issued_by);
CREATE INDEX transfer_orders_letter_document_id_idx  ON hr.transfer_orders (letter_document_id);
SELECT hr.attach_standard_triggers('hr.transfer_orders');

-- Rules; on draft -> issued also the snapshot, status kind and open-order checks.
-- SECURITY DEFINER so the snapshot and the open-order check see every row; it changes
-- only the order row the caller is updating (still subject to the caller's RLS).
CREATE FUNCTION hr.check_transfer_rules() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_kind text;
BEGIN
  PERFORM hr.assert_post_allowed(NEW.to_post_id, NEW.to_office_id);
  IF NEW.release_date IS NOT NULL AND NEW.release_date < NEW.order_date THEN
    RAISE EXCEPTION 'release_date % is before the order date %', NEW.release_date, NEW.order_date
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.joined_on IS NOT NULL AND NEW.release_date IS NOT NULL AND NEW.joined_on < NEW.release_date THEN
    RAISE EXCEPTION 'joined_on % is before release_date %', NEW.joined_on, NEW.release_date
      USING ERRCODE = 'check_violation';
  END IF;

  IF TG_OP = 'UPDATE' AND OLD.status = 'draft' AND NEW.status = 'issued' THEN
    SELECT p.office_id, p.post_id, p.designation_id
      INTO NEW.from_office_id, NEW.from_post_id, NEW.from_designation_id
      FROM hr.employee_postings p
     WHERE p.employee_id = NEW.employee_id
       AND p.effective_from <= NEW.order_date
       AND (p.effective_to IS NULL OR NEW.order_date < p.effective_to);
    IF NEW.from_office_id IS NULL THEN
      RAISE EXCEPTION 'The employee has no posting valid on the order date %', NEW.order_date
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.to_office_id = NEW.from_office_id THEN
      RAISE EXCEPTION 'A transfer must be to a different office'
        USING ERRCODE = 'check_violation';
    END IF;
    SELECT s.status_kind INTO v_kind
      FROM hr.employees e JOIN hr.employment_statuses s ON s.id = e.current_status_id
     WHERE e.id = NEW.employee_id;
    IF v_kind IS DISTINCT FROM 'active' THEN
      RAISE EXCEPTION 'Only an active employee can be transferred (status kind is %)', coalesce(v_kind, 'none')
        USING ERRCODE = 'check_violation';
    END IF;
    PERFORM hr.check_one_open_order(NEW.employee_id, 'transfer', NEW.id);
  END IF;
  RETURN NEW;
END
$$;

-- Shared joining side effect for transfers and promotions: close the open posting on
-- joined_on and open the new one. SECURITY DEFINER; checks edit and scope first.
CREATE FUNCTION hr.order_join() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_resource text := CASE TG_TABLE_NAME WHEN 'transfer_orders' THEN 'transfers' ELSE 'promotions' END;
  v_source   text := CASE TG_TABLE_NAME WHEN 'transfer_orders' THEN 'transfer' ELSE 'promotion' END;
  v_new      jsonb := to_jsonb(NEW);
  v_emp      hr.employees%ROWTYPE;
  v_post     hr.employee_postings%ROWTYPE;
BEGIN
  IF NOT hr.has_permission(v_resource, 'edit') THEN
    RAISE EXCEPTION 'Joining % % needs edit permission on %', TG_TABLE_NAME, NEW.id, v_resource
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NEW.joined_on IS NULL THEN
    RAISE EXCEPTION 'Joining % % needs joined_on', TG_TABLE_NAME, NEW.id
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT * INTO v_emp FROM hr.employees WHERE id = NEW.employee_id;
  IF NOT (hr.can_see_office(COALESCE(v_emp.current_office_id, v_emp.appointed_office_id))
          OR hr.can_see_office(NEW.to_office_id)) THEN
    RAISE EXCEPTION 'Joining % % needs the employee or the target office in your scope', TG_TABLE_NAME, NEW.id
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  SELECT * INTO v_post
    FROM hr.employee_postings
   WHERE employee_id = NEW.employee_id AND effective_to IS NULL
   FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The employee has no open posting to close'
      USING ERRCODE = 'check_violation';
  END IF;
  IF v_post.effective_from >= NEW.joined_on THEN
    RAISE EXCEPTION 'The current posting starts on %, not before joined_on %', v_post.effective_from, NEW.joined_on
      USING ERRCODE = 'check_violation';
  END IF;

  -- '[)': effective_to = joined_on means the last day is the day before joining.
  UPDATE hr.employee_postings SET effective_to = NEW.joined_on WHERE id = v_post.id;
  INSERT INTO hr.employee_postings (employee_id, office_id, department_id, designation_id, post_id,
                                    source, order_no, order_date, effective_from)
  VALUES (NEW.employee_id, NEW.to_office_id, NEW.to_department_id,
          COALESCE((v_new ->> 'to_designation_id')::uuid, v_post.designation_id),
          NEW.to_post_id, v_source, NEW.order_no, NEW.order_date, NEW.joined_on);

  PERFORM hr.refresh_employee_current(current_date, NEW.employee_id);
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_10_order_no BEFORE INSERT ON hr.transfer_orders
  FOR EACH ROW EXECUTE FUNCTION hr.set_order_no();
CREATE TRIGGER trg_10_order_status BEFORE UPDATE ON hr.transfer_orders
  FOR EACH ROW EXECUTE FUNCTION hr.check_order_status();
CREATE TRIGGER trg_15_new_order BEFORE INSERT ON hr.transfer_orders
  FOR EACH ROW EXECUTE FUNCTION hr.check_new_order();
CREATE TRIGGER trg_20_transfer_rules BEFORE INSERT OR UPDATE ON hr.transfer_orders
  FOR EACH ROW EXECUTE FUNCTION hr.check_transfer_rules();
CREATE TRIGGER trg_30_transfer_join BEFORE UPDATE ON hr.transfer_orders
  FOR EACH ROW WHEN (OLD.status = 'released' AND NEW.status = 'joined')
  EXECUTE FUNCTION hr.order_join();

-- =====================================================================================
-- Part E - promotion orders (resource promotions)
-- =====================================================================================

CREATE TABLE hr.promotion_orders (
  id                       uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  order_no                 TEXT        NOT NULL UNIQUE,
  order_date               DATE        NOT NULL,
  employee_id              uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  from_designation_id      uuid        NULL REFERENCES hr.designations (id) ON DELETE RESTRICT,
  from_post_id             uuid        NULL REFERENCES hr.posts (id) ON DELETE RESTRICT,
  from_office_id           uuid        NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  to_designation_id        uuid        NOT NULL REFERENCES hr.designations (id) ON DELETE RESTRICT,
  to_post_id               uuid        NOT NULL REFERENCES hr.posts (id) ON DELETE RESTRICT,
  to_office_id             uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  to_department_id         uuid        NULL REFERENCES hr.departments (id) ON DELETE RESTRICT,
  promotion_effective_date DATE        NOT NULL,          -- seniority date
  release_date             DATE        NULL,
  joined_on                DATE        NULL,
  status                   TEXT        NOT NULL DEFAULT 'draft'
                             CHECK (status IN ('draft', 'issued', 'released', 'joined', 'cancelled')),
  created_by               uuid        NOT NULL DEFAULT hr.current_user_id()
                             REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_by                uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_at                timestamptz NULL,
  letter_document_id       uuid        NULL REFERENCES hr.documents (id) ON DELETE RESTRICT,
  cancel_reason            TEXT        NULL,
  comments                 TEXT        NULL,
  created_at               timestamptz NOT NULL DEFAULT now(),
  updated_at               timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT promotion_orders_release_date_ck
    CHECK (status <> 'released' OR release_date IS NOT NULL)
);
CREATE INDEX promotion_orders_employee_id_idx         ON hr.promotion_orders (employee_id);
CREATE UNIQUE INDEX promotion_orders_one_open_uq      ON hr.promotion_orders (employee_id)
  WHERE status IN ('issued', 'released');
CREATE INDEX promotion_orders_from_designation_id_idx ON hr.promotion_orders (from_designation_id);
CREATE INDEX promotion_orders_from_post_id_idx        ON hr.promotion_orders (from_post_id);
CREATE INDEX promotion_orders_from_office_id_idx      ON hr.promotion_orders (from_office_id);
CREATE INDEX promotion_orders_to_designation_id_idx   ON hr.promotion_orders (to_designation_id);
CREATE INDEX promotion_orders_to_post_id_idx          ON hr.promotion_orders (to_post_id);
CREATE INDEX promotion_orders_to_office_id_idx        ON hr.promotion_orders (to_office_id);
CREATE INDEX promotion_orders_to_department_id_idx    ON hr.promotion_orders (to_department_id);
CREATE INDEX promotion_orders_created_by_idx          ON hr.promotion_orders (created_by);
CREATE INDEX promotion_orders_issued_by_idx           ON hr.promotion_orders (issued_by);
CREATE INDEX promotion_orders_letter_document_id_idx  ON hr.promotion_orders (letter_document_id);
SELECT hr.attach_standard_triggers('hr.promotion_orders');

-- Rules: more senior designation, post allowed at level; on issue the snapshot, status
-- kind and open-order checks; issued -> joined only within the same office.
-- SECURITY DEFINER for the same reason as hr.check_transfer_rules.
CREATE FUNCTION hr.check_promotion_rules() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_kind     text;
  v_cur_desg uuid;
  v_cur_rank smallint;
  v_new_rank smallint;
BEGIN
  PERFORM hr.assert_post_allowed(NEW.to_post_id, NEW.to_office_id);

  -- Compare with the snapshot once issued, otherwise with the current designation.
  v_cur_desg := COALESCE(NEW.from_designation_id,
                         (SELECT e.current_designation_id FROM hr.employees e WHERE e.id = NEW.employee_id));
  SELECT rank_order INTO v_cur_rank FROM hr.designations WHERE id = v_cur_desg;
  SELECT rank_order INTO v_new_rank FROM hr.designations WHERE id = NEW.to_designation_id;
  IF v_cur_rank IS NOT NULL AND v_new_rank >= v_cur_rank THEN
    RAISE EXCEPTION 'A promotion must be to a more senior designation (rank % is not above %)', v_new_rank, v_cur_rank
      USING ERRCODE = 'check_violation';
  END IF;

  IF TG_OP = 'UPDATE' AND OLD.status = 'draft' AND NEW.status = 'issued' THEN
    SELECT p.office_id, p.post_id, p.designation_id
      INTO NEW.from_office_id, NEW.from_post_id, NEW.from_designation_id
      FROM hr.employee_postings p
     WHERE p.employee_id = NEW.employee_id
       AND p.effective_from <= NEW.order_date
       AND (p.effective_to IS NULL OR NEW.order_date < p.effective_to);
    IF NEW.from_office_id IS NULL THEN
      RAISE EXCEPTION 'The employee has no posting valid on the order date %', NEW.order_date
        USING ERRCODE = 'check_violation';
    END IF;
    SELECT rank_order INTO v_cur_rank FROM hr.designations WHERE id = NEW.from_designation_id;
    IF v_new_rank >= v_cur_rank THEN
      RAISE EXCEPTION 'A promotion must be to a more senior designation (rank % is not above %)', v_new_rank, v_cur_rank
        USING ERRCODE = 'check_violation';
    END IF;
    SELECT s.status_kind INTO v_kind
      FROM hr.employees e JOIN hr.employment_statuses s ON s.id = e.current_status_id
     WHERE e.id = NEW.employee_id;
    IF v_kind IS DISTINCT FROM 'active' THEN
      RAISE EXCEPTION 'Only an active employee can be promoted (status kind is %)', coalesce(v_kind, 'none')
        USING ERRCODE = 'check_violation';
    END IF;
    PERFORM hr.check_one_open_order(NEW.employee_id, 'promotion', NEW.id);
  END IF;

  IF TG_OP = 'UPDATE' AND OLD.status = 'issued' AND NEW.status = 'joined'
     AND NEW.to_office_id IS DISTINCT FROM NEW.from_office_id THEN
    RAISE EXCEPTION 'A promotion to another office needs a release before joining'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_10_order_no BEFORE INSERT ON hr.promotion_orders
  FOR EACH ROW EXECUTE FUNCTION hr.set_order_no();
CREATE TRIGGER trg_10_order_status BEFORE UPDATE ON hr.promotion_orders
  FOR EACH ROW EXECUTE FUNCTION hr.check_order_status();
CREATE TRIGGER trg_15_new_order BEFORE INSERT ON hr.promotion_orders
  FOR EACH ROW EXECUTE FUNCTION hr.check_new_order();
CREATE TRIGGER trg_20_promotion_rules BEFORE INSERT OR UPDATE ON hr.promotion_orders
  FOR EACH ROW EXECUTE FUNCTION hr.check_promotion_rules();
CREATE TRIGGER trg_30_promotion_join BEFORE UPDATE ON hr.promotion_orders
  FOR EACH ROW WHEN (OLD.status IN ('issued', 'released') AND NEW.status = 'joined')
  EXECUTE FUNCTION hr.order_join();

-- =====================================================================================
-- Part F - charge handovers (resource service_events)
-- =====================================================================================

CREATE TABLE hr.charge_handovers (
  id                 uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  office_id          uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  post_id            uuid        NOT NULL REFERENCES hr.posts (id) ON DELETE RESTRICT,
  handed_over_by     uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  taken_over_by      uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  handover_date      DATE        NOT NULL,
  transfer_order_id  uuid        NULL,
  promotion_order_id uuid        NULL,
  remarks            TEXT        NULL,
  status             TEXT        NOT NULL DEFAULT 'draft'
                       CHECK (status IN ('draft', 'completed', 'cancelled')),
  completed_at       timestamptz NULL,
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT charge_handovers_two_people_ck CHECK (handed_over_by <> taken_over_by),
  CONSTRAINT charge_handovers_one_order_ck  CHECK (num_nonnulls(transfer_order_id, promotion_order_id) <= 1)
);
CREATE INDEX charge_handovers_office_id_idx      ON hr.charge_handovers (office_id);
CREATE INDEX charge_handovers_post_id_idx        ON hr.charge_handovers (post_id);
CREATE INDEX charge_handovers_handed_over_by_idx ON hr.charge_handovers (handed_over_by);
CREATE INDEX charge_handovers_taken_over_by_idx  ON hr.charge_handovers (taken_over_by);
SELECT hr.attach_standard_triggers('hr.charge_handovers');

CREATE TRIGGER trg_10_order_status BEFORE UPDATE ON hr.charge_handovers
  FOR EACH ROW EXECUTE FUNCTION hr.check_order_status();
CREATE TRIGGER trg_15_new_order BEFORE INSERT ON hr.charge_handovers
  FOR EACH ROW EXECUTE FUNCTION hr.check_new_order();

-- =====================================================================================
-- Incoming employees and open orders
-- =====================================================================================

-- True if the employee has a transfer or promotion order in status issued or released
-- whose target office the current user can see. SECURITY DEFINER: it reads the order
-- tables as rakub_owner (only owner_all applies there), so the order-table policies,
-- which call hr.can_see_employee -> hr.employees, are never evaluated from here.
CREATE FUNCTION hr.has_incoming_order(p_employee_id uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT EXISTS (SELECT 1 FROM hr.transfer_orders t
                  WHERE t.employee_id = p_employee_id
                    AND t.status IN ('issued', 'released')
                    AND hr.can_see_office(t.to_office_id))
      OR EXISTS (SELECT 1 FROM hr.promotion_orders p
                  WHERE p.employee_id = p_employee_id
                    AND p.status IN ('issued', 'released')
                    AND hr.can_see_office(p.to_office_id))
$$;

CREATE VIEW hr.v_open_orders WITH (security_invoker = true) AS
SELECT 'transfer'::text           AS order_kind,
       t.id                       AS order_id,
       t.order_no,
       t.employee_id,
       n.name_en,
       n.name_bn,
       t.from_office_id,
       fo.name_en                 AS from_office_name_en,
       t.to_office_id,
       tof.name_en                AS to_office_name_en,
       t.status,
       t.order_date,
       current_date - t.order_date AS days_open
  FROM hr.transfer_orders t
  LEFT JOIN hr.employee_names n
         ON n.employee_id = t.employee_id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.offices fo  ON fo.id  = t.from_office_id
  LEFT JOIN hr.offices tof ON tof.id = t.to_office_id
 WHERE t.status IN ('draft', 'issued', 'released')
UNION ALL
SELECT 'promotion'::text,
       p.id,
       p.order_no,
       p.employee_id,
       n.name_en,
       n.name_bn,
       p.from_office_id,
       fo.name_en,
       p.to_office_id,
       tof.name_en,
       p.status,
       p.order_date,
       current_date - p.order_date
  FROM hr.promotion_orders p
  LEFT JOIN hr.employee_names n
         ON n.employee_id = p.employee_id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.offices fo  ON fo.id  = p.from_office_id
  LEFT JOIN hr.offices tof ON tof.id = p.to_office_id
 WHERE p.status IN ('draft', 'issued', 'released');

-- =====================================================================================
-- Row-level security
-- =====================================================================================

ALTER TABLE hr.appointments     ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.appointments     FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.transfer_orders  ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.transfer_orders  FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.promotion_orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.promotion_orders FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.charge_handovers ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.charge_handovers FORCE ROW LEVEL SECURITY;

CREATE POLICY owner_all ON hr.appointments     FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.transfer_orders  FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.promotion_orders FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.charge_handovers FOR ALL TO rakub_owner USING (true) WITH CHECK (true);

-- appointments: place of posting in scope + permission on service_events.
CREATE POLICY appointments_select ON hr.appointments FOR SELECT TO rakub_app, rakub_report
  USING (hr.can_see_office(office_id) AND (SELECT hr.has_permission('service_events', 'view')));
CREATE POLICY appointments_insert ON hr.appointments FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (hr.can_see_office(office_id) AND (SELECT hr.has_permission('service_events', 'create')));
CREATE POLICY appointments_update ON hr.appointments FOR UPDATE TO rakub_app, rakub_report
  USING      (hr.can_see_office(office_id) AND (SELECT hr.has_permission('service_events', 'edit')))
  WITH CHECK (hr.can_see_office(office_id) AND (SELECT hr.has_permission('service_events', 'edit')));

-- transfer_orders: the employee or the target office in scope.
CREATE POLICY transfer_orders_select ON hr.transfer_orders FOR SELECT TO rakub_app, rakub_report
  USING (hr.can_see_employee(employee_id) OR hr.can_see_office(to_office_id));
CREATE POLICY transfer_orders_insert ON hr.transfer_orders FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('transfers', 'create')));
CREATE POLICY transfer_orders_update ON hr.transfer_orders FOR UPDATE TO rakub_app, rakub_report
  USING      ((hr.can_see_employee(employee_id) OR hr.can_see_office(to_office_id))
              AND (SELECT hr.has_permission('transfers', 'edit')))
  WITH CHECK ((hr.can_see_employee(employee_id) OR hr.can_see_office(to_office_id))
              AND (SELECT hr.has_permission('transfers', 'edit')));

-- promotion_orders: as transfers, on resource promotions.
CREATE POLICY promotion_orders_select ON hr.promotion_orders FOR SELECT TO rakub_app, rakub_report
  USING (hr.can_see_employee(employee_id) OR hr.can_see_office(to_office_id));
CREATE POLICY promotion_orders_insert ON hr.promotion_orders FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('promotions', 'create')));
CREATE POLICY promotion_orders_update ON hr.promotion_orders FOR UPDATE TO rakub_app, rakub_report
  USING      ((hr.can_see_employee(employee_id) OR hr.can_see_office(to_office_id))
              AND (SELECT hr.has_permission('promotions', 'edit')))
  WITH CHECK ((hr.can_see_employee(employee_id) OR hr.can_see_office(to_office_id))
              AND (SELECT hr.has_permission('promotions', 'edit')));

-- charge_handovers: office in scope + permission on service_events.
CREATE POLICY charge_handovers_select ON hr.charge_handovers FOR SELECT TO rakub_app, rakub_report
  USING (hr.can_see_office(office_id) AND (SELECT hr.has_permission('service_events', 'view')));
CREATE POLICY charge_handovers_insert ON hr.charge_handovers FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (hr.can_see_office(office_id) AND (SELECT hr.has_permission('service_events', 'create')));
CREATE POLICY charge_handovers_update ON hr.charge_handovers FOR UPDATE TO rakub_app, rakub_report
  USING      (hr.can_see_office(office_id) AND (SELECT hr.has_permission('service_events', 'edit')))
  WITH CHECK (hr.can_see_office(office_id) AND (SELECT hr.has_permission('service_events', 'edit')));

-- employees: the receiving office sees an incoming employee from issue until joining.
CREATE POLICY incoming_order ON hr.employees FOR SELECT TO rakub_app, rakub_report
  USING (hr.has_incoming_order(id));

-- =====================================================================================
-- Grants
-- =====================================================================================

-- Default privileges gave rakub_app INSERT and UPDATE on the view too; it is read-only.
REVOKE INSERT, UPDATE ON hr.v_open_orders FROM rakub_app;
GRANT SELECT ON hr.v_open_orders TO rakub_app, rakub_report;

GRANT EXECUTE ON FUNCTION hr.has_incoming_order(uuid) TO rakub_app, rakub_report;
-- Read-only catalog check; rakub_app may call it (t53).
GRANT EXECUTE ON FUNCTION hr.assert_rls_conventions() TO rakub_app;
-- hr.assert_post_allowed is called from the invoker trigger hr.check_appointment_rules.
GRANT EXECUTE ON FUNCTION hr.assert_post_allowed(uuid, uuid) TO rakub_app;
-- hr.check_one_open_order: no grant (called only from SECURITY DEFINER triggers).

SELECT hr.assert_rls_conventions();

COMMIT;

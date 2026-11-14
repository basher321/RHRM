-- 010_transfer_promotion_manpower.sql  (specs/09_db_transfer_promotion_manpower.md;
-- numbered 010 because 009 is 009_service_book)
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- Sanctioned posts and manpower position; transfer and stay requests; long stay;
-- promotion cycles with candidates and seniority; manpower statements.
--
-- History periods are '[)' (CLAUDE.md): postings "joined end-to-start" means
-- previous.effective_to = next.effective_from.
-- Views and statement functions are security invoker, so the viewer's employee
-- visibility applies (manpower figures count only employees the viewer can see).

BEGIN;

-- =====================================================================================
-- A. Sanctioned posts (resource organisation)
-- =====================================================================================

CREATE TABLE hr.sanctioned_posts (
  id               uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  office_id        uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  post_id          uuid        NOT NULL REFERENCES hr.posts (id) ON DELETE RESTRICT,
  designation_id   uuid        NULL REFERENCES hr.designations (id) ON DELETE RESTRICT,  -- NULL = any
  sanctioned_count SMALLINT    NOT NULL CHECK (sanctioned_count > 0),
  order_no         TEXT        NULL,
  effective_from   DATE        NOT NULL,
  effective_to     DATE        NULL,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now(),
  -- A NULL designation is its own key. The gist index also serves office_id.
  CONSTRAINT sanctioned_posts_no_overlap EXCLUDE USING gist (
    office_id WITH =,
    post_id WITH =,
    (COALESCE(designation_id, '00000000-0000-0000-0000-000000000000'::uuid)) WITH =,
    daterange(effective_from, effective_to, '[)') WITH &&)
);
CREATE INDEX sanctioned_posts_post_id_idx        ON hr.sanctioned_posts (post_id);
CREATE INDEX sanctioned_posts_designation_id_idx ON hr.sanctioned_posts (designation_id);
SELECT hr.attach_standard_triggers('hr.sanctioned_posts');

CREATE FUNCTION hr.check_sanctioned_post() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
BEGIN
  PERFORM hr.assert_post_allowed(NEW.post_id, NEW.office_id);
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_sanctioned_rules BEFORE INSERT OR UPDATE ON hr.sanctioned_posts
  FOR EACH ROW EXECUTE FUNCTION hr.check_sanctioned_post();

-- =====================================================================================
-- B. Manpower position
-- =====================================================================================

-- For each sanctioned row valid on p_as_of: filled = substantive postings valid on
-- p_as_of at that office and post (and designation when set) of employees whose status
-- kind is active or suspended; officiating = officiating postings at that post plus
-- current/additional charge postings whose charge_of_post_id is that post;
-- vacancy = sanctioned_count - filled.
CREATE FUNCTION hr.manpower_position(p_as_of date)
RETURNS TABLE (sanctioned_post_id uuid, office_id uuid, office_name_en text, post_id uuid,
               post_name_en text, designation_id uuid, designation_name_en text,
               sanctioned_count integer, filled integer, officiating integer, vacancy integer)
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  SELECT sp.id, sp.office_id, o.name_en, sp.post_id, po.name_en, sp.designation_id, d.name_en,
         sp.sanctioned_count::int, f.filled, f.officiating,
         sp.sanctioned_count - f.filled
    FROM hr.sanctioned_posts sp
    JOIN hr.offices o  ON o.id  = sp.office_id
    JOIN hr.posts   po ON po.id = sp.post_id
    LEFT JOIN hr.designations d ON d.id = sp.designation_id
    CROSS JOIN LATERAL (
      SELECT (count(*) FILTER (WHERE p.appointment_nature = 'substantive'
                                 AND p.post_id = sp.post_id))::int AS filled,
             (count(*) FILTER (WHERE (p.appointment_nature = 'officiating' AND p.post_id = sp.post_id)
                                  OR (p.appointment_nature IN ('current_charge', 'additional_charge')
                                      AND p.charge_of_post_id = sp.post_id)))::int AS officiating
        FROM hr.employee_postings p
        JOIN hr.employee_status_history sh
          ON sh.employee_id = p.employee_id
         AND sh.effective_from <= p_as_of
         AND (sh.effective_to IS NULL OR p_as_of < sh.effective_to)
        JOIN hr.employment_statuses st
          ON st.id = sh.status_id AND st.status_kind IN ('active', 'suspended')
       WHERE p.office_id = sp.office_id
         AND (p.post_id = sp.post_id OR p.charge_of_post_id = sp.post_id)
         AND (sp.designation_id IS NULL OR p.designation_id = sp.designation_id)
         AND p.effective_from <= p_as_of
         AND (p.effective_to IS NULL OR p_as_of < p.effective_to)
    ) f
   WHERE sp.effective_from <= p_as_of
     AND (sp.effective_to IS NULL OR p_as_of < sp.effective_to)
$$;

CREATE VIEW hr.v_manpower_position WITH (security_invoker = true) AS
SELECT * FROM hr.manpower_position(current_date);

CREATE VIEW hr.v_vacancies WITH (security_invoker = true) AS
SELECT * FROM hr.v_manpower_position WHERE vacancy > 0;

-- =====================================================================================
-- C. Transfer and stay requests (resource transfers)
-- =====================================================================================

CREATE TABLE hr.transfer_requests (
  id                    uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id           uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  request_kind          TEXT        NOT NULL CHECK (request_kind IN ('transfer', 'stay')),
  desired_office_id     uuid        NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  alternative_office_id uuid        NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  transfer_order_id     uuid        NULL REFERENCES hr.transfer_orders (id) ON DELETE RESTRICT,
  reason                TEXT        NOT NULL,
  status                TEXT        NOT NULL DEFAULT 'submitted'
                          CHECK (status IN ('submitted', 'forwarded', 'accepted', 'rejected', 'withdrawn')),
  submitted_by          uuid        NOT NULL DEFAULT hr.current_user_id()
                          REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  forwarded_by          uuid        NULL,
  decided_by            uuid        NULL,
  decided_at            timestamptz NULL,
  decision_note         TEXT        NULL,
  resulting_order_id    uuid        NULL REFERENCES hr.transfer_orders (id) ON DELETE RESTRICT,
  created_at            timestamptz NOT NULL DEFAULT now(),
  updated_at            timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT transfer_requests_kind_ck CHECK (
    (request_kind = 'transfer' AND desired_office_id IS NOT NULL AND transfer_order_id IS NULL)
    OR (request_kind = 'stay' AND transfer_order_id IS NOT NULL))
);
CREATE INDEX transfer_requests_employee_id_idx           ON hr.transfer_requests (employee_id);
CREATE UNIQUE INDEX transfer_requests_one_open_uq        ON hr.transfer_requests (employee_id)
  WHERE status IN ('submitted', 'forwarded');
CREATE INDEX transfer_requests_desired_office_id_idx     ON hr.transfer_requests (desired_office_id);
CREATE INDEX transfer_requests_alternative_office_id_idx ON hr.transfer_requests (alternative_office_id);
CREATE INDEX transfer_requests_transfer_order_id_idx     ON hr.transfer_requests (transfer_order_id);
CREATE INDEX transfer_requests_resulting_order_id_idx    ON hr.transfer_requests (resulting_order_id);
CREATE INDEX transfer_requests_submitted_by_idx          ON hr.transfer_requests (submitted_by);
SELECT hr.attach_standard_triggers('hr.transfer_requests');

-- Insert: status 'submitted', submitted_by = current user, no decision fields.
-- Update: final statuses never change; checked transitions; forward needs edit,
-- accept/reject needs approve by someone other than the submitter, withdraw only by the
-- employee's own user or the submitter; without edit, only the move to 'withdrawn'.
-- A transfer request may not target the employee's current office.
CREATE FUNCTION hr.check_transfer_request() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_me      uuid := hr.current_user_id();
  v_office  uuid;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'submitted' THEN
      RAISE EXCEPTION 'A new transfer request must start as submitted (got %)', NEW.status
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.submitted_by IS DISTINCT FROM v_me THEN
      RAISE EXCEPTION 'submitted_by must be the current user'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.forwarded_by IS NOT NULL OR NEW.decided_by IS NOT NULL OR NEW.decided_at IS NOT NULL THEN
      RAISE EXCEPTION 'forwarded_by, decided_by and decided_at are set only by the workflow'
        USING ERRCODE = 'check_violation';
    END IF;
  ELSE
    IF OLD.status IN ('accepted', 'rejected', 'withdrawn') THEN
      RAISE EXCEPTION 'Transfer request % is %; it can no longer change', OLD.id, OLD.status
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT hr.has_permission('transfers', 'edit')
       AND NOT (NEW.status = 'withdrawn'
                AND (to_jsonb(NEW) - 'status' - 'updated_at') = (to_jsonb(OLD) - 'status' - 'updated_at')) THEN
      RAISE EXCEPTION 'Without edit permission on transfers a request can only be withdrawn'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF NEW.submitted_by IS DISTINCT FROM OLD.submitted_by THEN
      RAISE EXCEPTION 'submitted_by cannot change'
        USING ERRCODE = 'check_violation';
    END IF;

    IF NEW.status IS DISTINCT FROM OLD.status THEN
      IF NOT ((OLD.status || '>' || NEW.status) = ANY (ARRAY[
                'submitted>forwarded', 'submitted>withdrawn', 'submitted>rejected',
                'forwarded>accepted', 'forwarded>rejected', 'forwarded>withdrawn'])) THEN
        RAISE EXCEPTION 'Status of transfer request % cannot change from % to %', OLD.id, OLD.status, NEW.status
          USING ERRCODE = 'check_violation';
      END IF;

      IF NEW.status = 'forwarded' THEN
        IF NOT hr.has_permission('transfers', 'edit') THEN
          RAISE EXCEPTION 'Forwarding a transfer request needs edit permission on transfers'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
        NEW.forwarded_by := v_me;
      ELSIF NEW.status IN ('accepted', 'rejected') THEN
        IF NOT hr.has_permission('transfers', 'approve') THEN
          RAISE EXCEPTION 'Deciding a transfer request needs approve permission on transfers'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
        IF v_me IS NOT DISTINCT FROM NEW.submitted_by THEN
          RAISE EXCEPTION 'The submitter cannot decide their own transfer request'
            USING ERRCODE = 'check_violation';
        END IF;
        NEW.decided_by := v_me;
        NEW.decided_at := now();
      ELSIF NEW.status = 'withdrawn' THEN
        IF NOT (coalesce(hr.current_employee_id() = NEW.employee_id, false)
                OR v_me IS NOT DISTINCT FROM NEW.submitted_by) THEN
          RAISE EXCEPTION 'Only the employee or the submitter can withdraw a transfer request'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
      END IF;
    ELSIF NEW.forwarded_by IS DISTINCT FROM OLD.forwarded_by
          OR NEW.decided_by IS DISTINCT FROM OLD.decided_by
          OR NEW.decided_at IS DISTINCT FROM OLD.decided_at THEN
      RAISE EXCEPTION 'forwarded_by, decided_by and decided_at are set only by the workflow'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  IF NEW.request_kind = 'transfer'
     AND (TG_OP = 'INSERT' OR NEW.desired_office_id IS DISTINCT FROM OLD.desired_office_id) THEN
    SELECT COALESCE(e.current_office_id, e.appointed_office_id) INTO v_office
      FROM hr.employees e WHERE e.id = NEW.employee_id;
    IF NEW.desired_office_id = v_office THEN
      RAISE EXCEPTION 'A transfer request must be to an office other than the current one'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

-- Moves an issued transfer order to 'stayed'. Checks approve on transfers first; a
-- released (or any non-issued) order cannot be stayed. No EXECUTE grant: called only
-- from the SECURITY DEFINER trigger below.
CREATE FUNCTION hr.stay_transfer_order(p_order_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_status text;
BEGIN
  IF NOT hr.has_permission('transfers', 'approve') THEN
    RAISE EXCEPTION 'Staying a transfer order needs approve permission on transfers'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT t.status INTO v_status FROM hr.transfer_orders t WHERE t.id = p_order_id FOR UPDATE;
  IF v_status IS DISTINCT FROM 'issued' THEN
    RAISE EXCEPTION 'Only an issued transfer order can be stayed; this order is % (a released order cannot be stayed)',
      coalesce(v_status, 'missing')
      USING ERRCODE = 'check_violation';
  END IF;
  UPDATE hr.transfer_orders SET status = 'stayed' WHERE id = p_order_id;
END
$$;

-- Accepted stay request -> stay the linked order (same statement: all or nothing).
CREATE FUNCTION hr.transfer_request_effects() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
BEGIN
  PERFORM hr.stay_transfer_order(NEW.transfer_order_id);
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_20_transfer_request_rules BEFORE INSERT OR UPDATE ON hr.transfer_requests
  FOR EACH ROW EXECUTE FUNCTION hr.check_transfer_request();
CREATE TRIGGER trg_40_transfer_request_effects AFTER UPDATE ON hr.transfer_requests
  FOR EACH ROW
  WHEN (OLD.status <> 'accepted' AND NEW.status = 'accepted' AND NEW.request_kind = 'stay')
  EXECUTE FUNCTION hr.transfer_request_effects();

-- =====================================================================================
-- D. Long stay
-- =====================================================================================

-- Start of the unbroken chain of postings at the same office as the posting valid on
-- p_as_of (joined end-to-start, any source). NULL when no posting is valid.
CREATE FUNCTION hr.continuous_stay_start(p_employee_id uuid, p_as_of date) RETURNS date
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  WITH RECURSIVE chain (office_id, effective_from) AS (
    SELECT p.office_id, p.effective_from
      FROM hr.employee_postings p
     WHERE p.employee_id = p_employee_id
       AND p.effective_from <= p_as_of
       AND (p.effective_to IS NULL OR p_as_of < p.effective_to)
    UNION ALL
    SELECT prev.office_id, prev.effective_from
      FROM chain c
      JOIN hr.employee_postings prev
        ON prev.employee_id = p_employee_id
       AND prev.effective_to = c.effective_from
       AND prev.office_id = c.office_id
  )
  SELECT min(chain.effective_from) FROM chain
$$;

CREATE FUNCTION hr.long_stay_employees(p_as_of date DEFAULT current_date, p_years integer DEFAULT NULL)
RETURNS TABLE (employee_id uuid, employee_no text, name_en text, designation text, office text,
               stay_since date, stay_text text)
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  WITH base AS (
    SELECT e.id AS emp_id, e.employee_no AS emp_no, p.office_id AS off_id,
           p.designation_id AS desg_id, hr.continuous_stay_start(e.id, p_as_of) AS since
      FROM hr.employees e
      JOIN hr.employee_postings p
        ON p.employee_id = e.id
       AND p.effective_from <= p_as_of
       AND (p.effective_to IS NULL OR p_as_of < p.effective_to)
      JOIN hr.employee_status_history sh
        ON sh.employee_id = e.id
       AND sh.effective_from <= p_as_of
       AND (sh.effective_to IS NULL OR p_as_of < sh.effective_to)
      JOIN hr.employment_statuses st ON st.id = sh.status_id AND st.status_kind = 'active'
  )
  SELECT b.emp_id, b.emp_no, n.name_en, d.name_en, o.name_en, b.since,
         hr.duration_between(b.since, p_as_of)
    FROM base b
    JOIN hr.offices o      ON o.id = b.off_id
    JOIN hr.designations d ON d.id = b.desg_id
    LEFT JOIN hr.employee_names n
           ON n.employee_id = b.emp_id
          AND n.effective_from <= p_as_of
          AND (n.effective_to IS NULL OR p_as_of < n.effective_to)
   WHERE b.since <= (p_as_of - make_interval(years => coalesce(p_years, hr.param('long_stay_years')::int)))::date
   ORDER BY b.since, b.emp_no
$$;

-- =====================================================================================
-- E. Promotion cycles and candidates (resource promotions)
-- =====================================================================================

CREATE TABLE hr.promotion_cycles (
  id                       uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  cycle_code               TEXT        NOT NULL UNIQUE,
  cycle_year               SMALLINT    NOT NULL,
  cycle_month              SMALLINT    NOT NULL CHECK (cycle_month IN (6, 12)),
  from_designation_id      uuid        NOT NULL REFERENCES hr.designations (id) ON DELETE RESTRICT,
  to_designation_id        uuid        NOT NULL REFERENCES hr.designations (id) ON DELETE RESTRICT,
  eligibility_date         DATE        NOT NULL,
  min_years_in_designation SMALLINT    NOT NULL CHECK (min_years_in_designation >= 0),
  vacancies_count          SMALLINT    NOT NULL CHECK (vacancies_count >= 0),
  board_date               DATE        NULL,
  status                   TEXT        NOT NULL DEFAULT 'draft'
                             CHECK (status IN ('draft', 'open', 'board_done', 'closed')),
  created_at               timestamptz NOT NULL DEFAULT now(),
  updated_at               timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX promotion_cycles_from_designation_id_idx ON hr.promotion_cycles (from_designation_id);
CREATE INDEX promotion_cycles_to_designation_id_idx   ON hr.promotion_cycles (to_designation_id);
SELECT hr.attach_standard_triggers('hr.promotion_cycles');

CREATE TABLE hr.promotion_candidates (
  id                        uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  cycle_id                  uuid        NOT NULL REFERENCES hr.promotion_cycles (id) ON DELETE RESTRICT,
  employee_id               uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  designation_since         DATE        NOT NULL,
  years_in_designation_x100 INTEGER     NOT NULL,
  seniority_rank            INTEGER     NOT NULL,
  board_marks_x100          INTEGER     NULL CHECK (board_marks_x100 BETWEEN 0 AND 10000),
  result                    TEXT        NOT NULL DEFAULT 'pending'
                              CHECK (result IN ('pending', 'recommended', 'not_recommended', 'deferred')),
  promotion_order_id        uuid        NULL REFERENCES hr.promotion_orders (id) ON DELETE RESTRICT,
  remarks                   TEXT        NULL,
  created_at                timestamptz NOT NULL DEFAULT now(),
  updated_at                timestamptz NOT NULL DEFAULT now(),
  -- Also serves as the index for the cycle_id foreign key.
  CONSTRAINT promotion_candidates_cycle_employee_uq UNIQUE (cycle_id, employee_id),
  -- DEFERRABLE so ranks can be renumbered in one statement.
  CONSTRAINT promotion_candidates_cycle_rank_uq UNIQUE (cycle_id, seniority_rank)
    DEFERRABLE INITIALLY IMMEDIATE
);
CREATE INDEX promotion_candidates_employee_id_idx        ON hr.promotion_candidates (employee_id);
CREATE INDEX promotion_candidates_promotion_order_id_idx ON hr.promotion_candidates (promotion_order_id);
SELECT hr.attach_standard_triggers('hr.promotion_candidates');

-- Target more senior than source; new cycles start as draft; transitions draft->open,
-- open->board_done, board_done->closed; closed never changes; at board_done the
-- recommended count may not exceed vacancies_count. SECURITY DEFINER so the count sees
-- every candidate; it changes nothing.
CREATE FUNCTION hr.check_promotion_cycle() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_from smallint;
  v_to   smallint;
  v_rec  int;
BEGIN
  SELECT rank_order INTO v_from FROM hr.designations WHERE id = NEW.from_designation_id;
  SELECT rank_order INTO v_to   FROM hr.designations WHERE id = NEW.to_designation_id;
  IF v_to >= v_from THEN
    RAISE EXCEPTION 'A promotion cycle must lead to a more senior designation (rank % is not above %)', v_to, v_from
      USING ERRCODE = 'check_violation';
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'draft' THEN
      RAISE EXCEPTION 'A new promotion cycle must start as draft (got %)', NEW.status
        USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
  END IF;

  IF OLD.status = 'closed' THEN
    RAISE EXCEPTION 'Promotion cycle % is closed; it can no longer change', OLD.cycle_code
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    IF NOT ((OLD.status || '>' || NEW.status) = ANY (ARRAY['draft>open', 'open>board_done', 'board_done>closed'])) THEN
      RAISE EXCEPTION 'Status of promotion cycle % cannot change from % to %', OLD.cycle_code, OLD.status, NEW.status
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.status = 'board_done' THEN
      SELECT count(*) INTO v_rec FROM hr.promotion_candidates
       WHERE cycle_id = NEW.id AND result = 'recommended';
      IF v_rec > NEW.vacancies_count THEN
        RAISE EXCEPTION 'Cycle % has % recommended candidates but only % vacancies', NEW.cycle_code, v_rec, NEW.vacancies_count
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_cycle_rules BEFORE INSERT OR UPDATE ON hr.promotion_cycles
  FOR EACH ROW EXECUTE FUNCTION hr.check_promotion_cycle();

-- Candidates may be added only while the cycle is draft or open; a result may change
-- only while the cycle is open. SECURITY DEFINER to read the cycle; changes nothing.
CREATE FUNCTION hr.check_promotion_candidate() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_status text;
BEGIN
  SELECT status INTO v_status FROM hr.promotion_cycles WHERE id = NEW.cycle_id;
  IF TG_OP = 'INSERT' AND v_status NOT IN ('draft', 'open') THEN
    RAISE EXCEPTION 'Candidates can be added only while the cycle is draft or open (it is %)', v_status
      USING ERRCODE = 'check_violation';
  END IF;
  IF TG_OP = 'UPDATE' AND NEW.result IS DISTINCT FROM OLD.result AND v_status <> 'open' THEN
    RAISE EXCEPTION 'A result can change only while the cycle is open (it is %)', v_status
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_candidate_rules BEFORE INSERT OR UPDATE ON hr.promotion_candidates
  FOR EACH ROW EXECUTE FUNCTION hr.check_promotion_candidate();

-- Start of the unbroken holding of the designation valid on p_as_of: walk back through
-- postings with the same designation joined end-to-start. For the earliest posting, if
-- it comes from a promotion order (matched by order_no), use that order's
-- promotion_effective_date.
CREATE FUNCTION hr.designation_since(p_employee_id uuid, p_as_of date) RETURNS date
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  WITH RECURSIVE chain (designation_id, effective_from, source, order_no, depth) AS (
    SELECT p.designation_id, p.effective_from, p.source, p.order_no, 0
      FROM hr.employee_postings p
     WHERE p.employee_id = p_employee_id
       AND p.effective_from <= p_as_of
       AND (p.effective_to IS NULL OR p_as_of < p.effective_to)
    UNION ALL
    SELECT prev.designation_id, prev.effective_from, prev.source, prev.order_no, c.depth + 1
      FROM chain c
      JOIN hr.employee_postings prev
        ON prev.employee_id = p_employee_id
       AND prev.effective_to = c.effective_from
       AND prev.designation_id = c.designation_id
  ),
  first_posting AS (
    SELECT * FROM chain ORDER BY depth DESC LIMIT 1
  )
  SELECT CASE WHEN f.source = 'promotion'
              THEN coalesce((SELECT po.promotion_effective_date FROM hr.promotion_orders po
                              WHERE po.order_no = f.order_no), f.effective_from)
              ELSE f.effective_from END
    FROM first_posting f
$$;

-- Adds every eligible employee not yet a candidate and renumbers all ranks of the cycle.
-- SECURITY DEFINER (a cycle is bank-wide); checks edit on promotions first.
CREATE FUNCTION hr.build_promotion_candidates(p_cycle_id uuid) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_cycle hr.promotion_cycles%ROWTYPE;
  v_added int;
BEGIN
  IF NOT hr.has_permission('promotions', 'edit') THEN
    RAISE EXCEPTION 'Building promotion candidates needs edit permission on promotions'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO v_cycle FROM hr.promotion_cycles WHERE id = p_cycle_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Promotion cycle % does not exist', p_cycle_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF v_cycle.status NOT IN ('draft', 'open') THEN
    RAISE EXCEPTION 'Candidates can be built only while the cycle is draft or open (it is %)', v_cycle.status
      USING ERRCODE = 'check_violation';
  END IF;

  WITH holders AS (
    SELECT e.id AS employee_id, e.employee_no,
           hr.designation_since(e.id, v_cycle.eligibility_date) AS designation_since
      FROM hr.employee_postings p
      JOIN hr.employees e ON e.id = p.employee_id
      JOIN hr.employee_status_history sh
        ON sh.employee_id = e.id
       AND sh.effective_from <= v_cycle.eligibility_date
       AND (sh.effective_to IS NULL OR v_cycle.eligibility_date < sh.effective_to)
      JOIN hr.employment_statuses st ON st.id = sh.status_id AND st.status_kind = 'active'
     WHERE p.designation_id = v_cycle.from_designation_id
       AND p.effective_from <= v_cycle.eligibility_date
       AND (p.effective_to IS NULL OR v_cycle.eligibility_date < p.effective_to)
       AND NOT EXISTS (
             SELECT 1 FROM hr.punishments pu
              WHERE pu.employee_id = e.id
                AND pu.status = 'issued'
                AND (pu.punishment_kind = 'withholding_promotion' OR pu.severity = 'major')
                AND pu.effective_from <= v_cycle.eligibility_date
                AND (pu.effective_to IS NULL OR pu.effective_to >= v_cycle.eligibility_date))
  ),
  eligible AS (
    SELECT h.*,
           (extract(year  FROM age(v_cycle.eligibility_date, h.designation_since))::int * 12
            + extract(month FROM age(v_cycle.eligibility_date, h.designation_since))::int) AS months
      FROM holders h
  )
  INSERT INTO hr.promotion_candidates
    (cycle_id, employee_id, designation_since, years_in_designation_x100, seniority_rank)
  SELECT p_cycle_id, el.employee_id, el.designation_since, el.months * 100 / 12,
         coalesce((SELECT max(pc.seniority_rank) FROM hr.promotion_candidates pc
                    WHERE pc.cycle_id = p_cycle_id), 0)
         + row_number() OVER (ORDER BY el.employee_no)     -- temporary; renumbered below
    FROM eligible el
   WHERE el.months >= v_cycle.min_years_in_designation * 12
     AND NOT EXISTS (SELECT 1 FROM hr.promotion_candidates pc
                      WHERE pc.cycle_id = p_cycle_id AND pc.employee_id = el.employee_id);
  GET DIAGNOSTICS v_added = ROW_COUNT;

  -- Seniority: designation_since, then joining_date, then date_of_birth, then employee_no.
  UPDATE hr.promotion_candidates pc
     SET seniority_rank = r.rnk
    FROM (SELECT pc2.id,
                 row_number() OVER (ORDER BY pc2.designation_since, e.joining_date,
                                             e.date_of_birth, e.employee_no) AS rnk
            FROM hr.promotion_candidates pc2
            JOIN hr.employees e ON e.id = pc2.employee_id
           WHERE pc2.cycle_id = p_cycle_id) r
   WHERE pc.id = r.id AND pc.seniority_rank <> r.rnk;

  RETURN v_added;
END
$$;

-- =====================================================================================
-- F. Statements (security invoker)
-- =====================================================================================

-- Per designation: active, suspended or prl employees, ranked as in E as of today.
CREATE VIEW hr.v_seniority_list WITH (security_invoker = true) AS
SELECT row_number() OVER (PARTITION BY e.current_designation_id
                          ORDER BY ds.since, e.joining_date, e.date_of_birth, e.employee_no) AS seniority_rank,
       n.name_en,
       d.name_en            AS designation_name_en,
       o.name_en            AS office_name_en,
       ds.since             AS designation_since,
       e.joining_date,
       e.date_of_birth,
       hr.duration_between(e.date_of_birth, current_date) AS age_text
  FROM hr.employees e
  JOIN hr.employment_statuses st
    ON st.id = e.current_status_id AND st.status_kind IN ('active', 'suspended', 'prl')
  JOIN hr.designations d ON d.id = e.current_designation_id
  LEFT JOIN hr.offices o ON o.id = e.current_office_id
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  CROSS JOIN LATERAL (SELECT hr.designation_since(e.id, current_date) AS since) ds;

CREATE VIEW hr.v_promotion_information_sheet WITH (security_invoker = true) AS
SELECT n.name_en,
       d.name_en   AS designation_name_en,
       o.name_en   AS office_name_en,
       he.exam_name AS highest_exam_name,
       hl.name_en  AS highest_exam_level_en,
       hd.name_en  AS home_district_name_en,
       e.date_of_birth,
       c.seniority_rank,
       c.result,
       c.remarks
  FROM hr.promotion_candidates c
  JOIN hr.employees e ON e.id = c.employee_id
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
  LEFT JOIN hr.offices o ON o.id = e.current_office_id
  LEFT JOIN hr.geo_districts hd ON hd.id = e.home_district_id
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN LATERAL hr.highest_education(e.id) he ON true
  LEFT JOIN hr.exam_levels hl ON hl.id = he.exam_level_id;

-- One row per employee who is not separated, ordered by current post.
CREATE VIEW hr.v_post_wise_statement WITH (security_invoker = true) AS
SELECT po.name_en  AS post_name_en,
       o.name_en   AS office_name_en,
       d.name_en   AS designation_name_en,
       n.name_en,
       extract(year FROM age(current_date, e.date_of_birth))::int AS age_years
  FROM hr.employees e
  JOIN hr.employment_statuses st ON st.id = e.current_status_id AND st.status_kind <> 'separated'
  JOIN hr.posts po ON po.id = e.current_post_id
  LEFT JOIN hr.offices o ON o.id = e.current_office_id
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
 ORDER BY po.sort_order, po.name_en, o.name_en, n.name_en;

-- Employees not separated on p_as_of, by age band and the designation valid that day.
CREATE FUNCTION hr.age_wise_statement(p_as_of date)
RETURNS TABLE (age_band text, designation text, employees integer)
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  SELECT t.band, d.name_en, count(*)::int
    FROM (
      SELECT CASE WHEN x.age < 30 THEN 'under 30'
                  WHEN x.age < 40 THEN '30-39'
                  WHEN x.age < 50 THEN '40-49'
                  WHEN x.age < 55 THEN '50-54'
                  WHEN x.age < 59 THEN '55-58'
                  ELSE '59+' END AS band,
             CASE WHEN x.age < 30 THEN 1 WHEN x.age < 40 THEN 2 WHEN x.age < 50 THEN 3
                  WHEN x.age < 55 THEN 4 WHEN x.age < 59 THEN 5 ELSE 6 END AS band_order,
             p.designation_id
        FROM hr.employees e
        JOIN hr.employee_postings p
          ON p.employee_id = e.id
         AND p.effective_from <= p_as_of
         AND (p.effective_to IS NULL OR p_as_of < p.effective_to)
        JOIN hr.employee_status_history sh
          ON sh.employee_id = e.id
         AND sh.effective_from <= p_as_of
         AND (sh.effective_to IS NULL OR p_as_of < sh.effective_to)
        JOIN hr.employment_statuses st ON st.id = sh.status_id AND st.status_kind <> 'separated'
        CROSS JOIN LATERAL (SELECT extract(year FROM age(p_as_of, e.date_of_birth))::int AS age) x
    ) t
    JOIN hr.designations d ON d.id = t.designation_id
   GROUP BY t.band, t.band_order, d.name_en, d.rank_order
   ORDER BY d.rank_order, t.band_order
$$;

-- Transfer and promotion orders joined between p_from and p_to (inclusive).
CREATE FUNCTION hr.movement_statement(p_from date, p_to date)
RETURNS TABLE (employee_id uuid, name text, movement text, from_office text, to_office text,
               from_designation text, to_designation text, joined_on date, order_no text)
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  SELECT m.emp_id, n.name_en, m.movement, fo.name_en, tof.name_en, fd.name_en,
         coalesce(td.name_en, fd.name_en), m.joined, m.ord_no
    FROM (
      SELECT t.employee_id AS emp_id, 'transfer'::text AS movement, t.from_office_id AS from_off,
             t.to_office_id AS to_off, t.from_designation_id AS from_desg,
             t.to_designation_id AS to_desg, t.joined_on AS joined, t.order_no AS ord_no
        FROM hr.transfer_orders t
       WHERE t.status = 'joined' AND t.joined_on BETWEEN p_from AND p_to
      UNION ALL
      SELECT pr.employee_id, 'promotion', pr.from_office_id, pr.to_office_id,
             pr.from_designation_id, pr.to_designation_id, pr.joined_on, pr.order_no
        FROM hr.promotion_orders pr
       WHERE pr.status = 'joined' AND pr.joined_on BETWEEN p_from AND p_to
    ) m
    LEFT JOIN hr.offices fo       ON fo.id  = m.from_off
    LEFT JOIN hr.offices tof      ON tof.id = m.to_off
    LEFT JOIN hr.designations fd  ON fd.id  = m.from_desg
    LEFT JOIN hr.designations td  ON td.id  = m.to_desg
    LEFT JOIN hr.employee_names n
           ON n.employee_id = m.emp_id
          AND n.effective_from <= current_date
          AND (n.effective_to IS NULL OR current_date < n.effective_to)
   ORDER BY m.joined, m.ord_no
$$;

-- =====================================================================================
-- Row-level security
-- =====================================================================================

ALTER TABLE hr.sanctioned_posts     ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.sanctioned_posts     FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.transfer_requests    ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.transfer_requests    FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.promotion_cycles     ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.promotion_cycles     FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.promotion_candidates ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.promotion_candidates FORCE ROW LEVEL SECURITY;

CREATE POLICY owner_all ON hr.sanctioned_posts     FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.transfer_requests    FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.promotion_cycles     FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.promotion_candidates FOR ALL TO rakub_owner USING (true) WITH CHECK (true);

-- sanctioned_posts: office in scope; writes need organisation create/edit.
CREATE POLICY sanctioned_posts_select ON hr.sanctioned_posts FOR SELECT TO rakub_app, rakub_report
  USING (hr.can_see_office(office_id));
CREATE POLICY sanctioned_posts_insert ON hr.sanctioned_posts FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (hr.can_see_office(office_id) AND (SELECT hr.has_permission('organisation', 'create')));
CREATE POLICY sanctioned_posts_update ON hr.sanctioned_posts FOR UPDATE TO rakub_app, rakub_report
  USING      (hr.can_see_office(office_id) AND (SELECT hr.has_permission('organisation', 'edit')))
  WITH CHECK (hr.can_see_office(office_id) AND (SELECT hr.has_permission('organisation', 'edit')));

-- transfer_requests: own requests need no permission; the trigger limits non-editors
-- to withdrawing.
CREATE POLICY transfer_requests_select ON hr.transfer_requests FOR SELECT TO rakub_app, rakub_report
  USING (hr.can_see_employee(employee_id));
CREATE POLICY transfer_requests_insert ON hr.transfer_requests FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (employee_id = (SELECT hr.current_employee_id())
              OR (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('transfers', 'create'))));
CREATE POLICY transfer_requests_update ON hr.transfer_requests FOR UPDATE TO rakub_app, rakub_report
  USING      (hr.can_see_employee(employee_id)
              AND ((SELECT hr.has_permission('transfers', 'edit'))
                   OR employee_id = (SELECT hr.current_employee_id())
                   OR submitted_by = (SELECT hr.current_user_id())))
  WITH CHECK (hr.can_see_employee(employee_id)
              AND ((SELECT hr.has_permission('transfers', 'edit'))
                   OR employee_id = (SELECT hr.current_employee_id())
                   OR submitted_by = (SELECT hr.current_user_id())));

-- promotion_cycles: permission on promotions.
CREATE POLICY promotion_cycles_select ON hr.promotion_cycles FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('promotions', 'view')));
CREATE POLICY promotion_cycles_insert ON hr.promotion_cycles FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('promotions', 'create')));
CREATE POLICY promotion_cycles_update ON hr.promotion_cycles FOR UPDATE TO rakub_app, rakub_report
  USING      ((SELECT hr.has_permission('promotions', 'edit')))
  WITH CHECK ((SELECT hr.has_permission('promotions', 'edit')));

-- promotion_candidates: the employee in view + permission on promotions.
CREATE POLICY promotion_candidates_select ON hr.promotion_candidates FOR SELECT TO rakub_app, rakub_report
  USING (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('promotions', 'view')));
CREATE POLICY promotion_candidates_insert ON hr.promotion_candidates FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('promotions', 'create')));
CREATE POLICY promotion_candidates_update ON hr.promotion_candidates FOR UPDATE TO rakub_app, rakub_report
  USING      (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('promotions', 'edit')))
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('promotions', 'edit')));

-- =====================================================================================
-- Grants
-- =====================================================================================

-- Default privileges gave rakub_app INSERT and UPDATE on the views too; they are read-only.
REVOKE INSERT, UPDATE ON hr.v_manpower_position, hr.v_vacancies, hr.v_seniority_list,
                         hr.v_promotion_information_sheet, hr.v_post_wise_statement FROM rakub_app;
GRANT SELECT ON hr.v_manpower_position, hr.v_vacancies, hr.v_seniority_list,
                hr.v_promotion_information_sheet, hr.v_post_wise_statement TO rakub_app, rakub_report;

GRANT EXECUTE ON FUNCTION hr.manpower_position(date)                TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.continuous_stay_start(uuid, date)      TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.long_stay_employees(date, integer)     TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.designation_since(uuid, date)          TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.age_wise_statement(date)               TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.movement_statement(date, date)         TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.build_promotion_candidates(uuid)       TO rakub_app;
-- hr.stay_transfer_order and the trigger functions: no grants.

SELECT hr.assert_rls_conventions();

COMMIT;

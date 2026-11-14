-- 011_acr.sql  (specs/10_db_acr.md; numbered 011 because 010 is
-- 010_transfer_promotion_manpower)
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- ACR / APA (M07): form templates and items, score bands, ACRs with the request ->
-- self part -> rating -> countersigning -> HR mark check -> employee response -> final
-- workflow, item scores, rater replacement, due lists and the ACR average for
-- promotion. Starter rows: db/seed/010_acr.sql.
--
-- Actors are recognised by identity: the employee, rater and countersigner through the
-- employee linked to the current user (hr.current_employee_id()); HR through acr
-- permission plus visibility of the employee.
-- The rater/countersigner columns and the score columns (total, band, adverse) can be
-- changed only by SECURITY DEFINER code (current_user = rakub_owner): hr.replace_acr_rater
-- and hr.acr_recompute. The workflow trigger computes the score on entering marks_checked.
-- ACR periods are inclusive at both ends ('[]'): an ACR covers whole days and is not a
-- history row.

BEGIN;

-- =====================================================================================
-- A. Form templates and items (resource acr)
-- =====================================================================================

CREATE TABLE hr.acr_form_templates (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  template_code  TEXT        NOT NULL UNIQUE,
  category       TEXT        NOT NULL
                   CHECK (category IN ('officer_ho', 'officer_field_zm_manager', 'officer_field_other',
                                       'officer_zao', 'officer_audit', 'officer_other',
                                       'staff_ho', 'staff_field', 'staff_other')),
  version        SMALLINT    NOT NULL,
  name_en        TEXT        NOT NULL,
  name_bn        TEXT        NULL,
  is_provisional BOOLEAN     NOT NULL DEFAULT true,
  is_active      BOOLEAN     NOT NULL DEFAULT true,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT acr_form_templates_category_version_uq UNIQUE (category, version)
);
-- At most one active template per category.
CREATE UNIQUE INDEX acr_form_templates_one_active_uq ON hr.acr_form_templates (category) WHERE is_active;
SELECT hr.attach_standard_triggers('hr.acr_form_templates');

CREATE TABLE hr.acr_form_items (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  template_id    uuid        NOT NULL REFERENCES hr.acr_form_templates (id) ON DELETE RESTRICT,
  item_code      TEXT        NOT NULL,
  label_en       TEXT        NOT NULL,
  label_bn       TEXT        NULL,
  max_marks_x100 INTEGER     NOT NULL CHECK (max_marks_x100 > 0),
  sort_order     SMALLINT    NOT NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  -- Also serves as the index for the template_id foreign key.
  CONSTRAINT acr_form_items_template_item_uq UNIQUE (template_id, item_code)
);
SELECT hr.attach_standard_triggers('hr.acr_form_items');

-- =====================================================================================
-- B. Score bands
-- =====================================================================================

CREATE TABLE hr.acr_score_bands (
  id         uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  band_code  TEXT        NOT NULL UNIQUE,
  name_en    TEXT        NOT NULL,
  name_bn    TEXT        NULL,
  min_x100   INTEGER     NOT NULL,
  max_x100   INTEGER     NOT NULL,
  is_adverse BOOLEAN     NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT acr_score_bands_range_ck CHECK (0 <= min_x100 AND min_x100 <= max_x100 AND max_x100 <= 10000),
  CONSTRAINT acr_score_bands_no_overlap EXCLUDE USING gist (int4range(min_x100, max_x100, '[]') WITH &&)
);
SELECT hr.attach_standard_triggers('hr.acr_score_bands');

CREATE FUNCTION hr.acr_band_for(p_score_x100 integer) RETURNS hr.acr_score_bands
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  SELECT b.* FROM hr.acr_score_bands b
   WHERE p_score_x100 BETWEEN b.min_x100 AND b.max_x100
   LIMIT 1
$$;

-- =====================================================================================
-- C. ACRs (resource acr)
-- =====================================================================================

CREATE TABLE hr.acrs (
  id                        uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id               uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  acr_year                  SMALLINT    NOT NULL,
  period_from               DATE        NOT NULL,
  period_to                 DATE        NOT NULL,
  template_id               uuid        NOT NULL REFERENCES hr.acr_form_templates (id) ON DELETE RESTRICT,
  office_id                 uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  rater_employee_id         uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  countersigner_employee_id uuid        NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  due_date                  DATE        NOT NULL,
  self_data                 jsonb       NOT NULL DEFAULT '{}',
  self_submitted_at         timestamptz NULL,
  rated_at                  timestamptz NULL,
  countersigned_at          timestamptz NULL,
  marks_checked_at          timestamptz NULL,
  employee_response_at      timestamptz NULL,
  finalised_at              timestamptz NULL,
  employee_response_note    TEXT        NULL,
  rater_comment             TEXT        NULL,
  countersigner_comment     TEXT        NULL,
  total_score_x100          INTEGER     NULL,
  band_code                 TEXT        NULL,
  is_adverse                BOOLEAN     NULL,
  status                    TEXT        NOT NULL DEFAULT 'requested'
                              CHECK (status IN ('requested', 'self_submitted', 'rated', 'countersigned',
                                                'marks_checked', 'accepted', 'disputed', 'final', 'cancelled')),
  created_by                uuid        NOT NULL DEFAULT hr.current_user_id()
                              REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  created_at                timestamptz NOT NULL DEFAULT now(),
  updated_at                timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT acrs_period_ck CHECK (period_to >= period_from
                                   AND extract(year FROM period_from) = acr_year
                                   AND extract(year FROM period_to) = acr_year),
  CONSTRAINT acrs_rater_ck CHECK (rater_employee_id <> employee_id),
  CONSTRAINT acrs_countersigner_ck CHECK (countersigner_employee_id IS NULL
                                          OR (countersigner_employee_id <> employee_id
                                              AND countersigner_employee_id <> rater_employee_id)),
  -- Its gist index also serves the employee_id foreign key.
  CONSTRAINT acrs_no_overlap EXCLUDE USING gist
    (employee_id WITH =, daterange(period_from, period_to, '[]') WITH &&)
    WHERE (status <> 'cancelled')
);
CREATE INDEX acrs_template_id_idx               ON hr.acrs (template_id);
CREATE INDEX acrs_office_id_idx                 ON hr.acrs (office_id);
CREATE INDEX acrs_rater_employee_id_idx         ON hr.acrs (rater_employee_id);
CREATE INDEX acrs_countersigner_employee_id_idx ON hr.acrs (countersigner_employee_id);
CREATE INDEX acrs_created_by_idx                ON hr.acrs (created_by);
CREATE INDEX acrs_employee_id_idx               ON hr.acrs (employee_id);
SELECT hr.attach_standard_triggers('hr.acrs');

-- =====================================================================================
-- D. Item scores
-- =====================================================================================

CREATE TABLE hr.acr_item_scores (
  id          uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  acr_id      uuid        NOT NULL REFERENCES hr.acrs (id) ON DELETE RESTRICT,
  item_id     uuid        NOT NULL REFERENCES hr.acr_form_items (id) ON DELETE RESTRICT,
  entered_by  TEXT        NOT NULL CHECK (entered_by IN ('rater', 'countersigner', 'hr')),
  marks_x100  INTEGER     NOT NULL CHECK (marks_x100 >= 0),
  reason      TEXT        NULL,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now(),
  -- Also serves as the index for the acr_id foreign key.
  CONSTRAINT acr_item_scores_uq UNIQUE (acr_id, item_id, entered_by)
);
CREATE INDEX acr_item_scores_item_id_idx ON hr.acr_item_scores (item_id);
SELECT hr.attach_standard_triggers('hr.acr_item_scores');

-- =====================================================================================
-- E. Rater changes (append-only log; written only by hr.replace_acr_rater)
-- =====================================================================================

CREATE TABLE hr.acr_rater_changes (
  id              uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  acr_id          uuid        NOT NULL REFERENCES hr.acrs (id) ON DELETE RESTRICT,
  role            TEXT        NOT NULL CHECK (role IN ('rater', 'countersigner')),
  old_employee_id uuid        NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  new_employee_id uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  reason          TEXT        NOT NULL,
  changed_by      uuid        NOT NULL DEFAULT hr.current_user_id()
                    REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  created_at      timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX acr_rater_changes_acr_id_idx          ON hr.acr_rater_changes (acr_id);
CREATE INDEX acr_rater_changes_old_employee_id_idx ON hr.acr_rater_changes (old_employee_id);
CREATE INDEX acr_rater_changes_new_employee_id_idx ON hr.acr_rater_changes (new_employee_id);
CREATE INDEX acr_rater_changes_changed_by_idx      ON hr.acr_rater_changes (changed_by);
SELECT hr.attach_standard_triggers('hr.acr_rater_changes');

-- =====================================================================================
-- Scoring
-- =====================================================================================

-- Final mark per item = hr, else countersigner, else rater (0 if none).
-- total = (2 x sum(final) x 10000 + sum(max)) / (2 x sum(max)): integer, rounded half
-- up. SECURITY INVOKER: callers see only the score rows their RLS allows (an employee
-- before marks_checked sees none). hr.acr_recompute calls it as rakub_owner.
CREATE FUNCTION hr.acr_total(p_acr_id uuid) RETURNS integer
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  WITH items AS (
    SELECT i.id, i.max_marks_x100
      FROM hr.acrs a
      JOIN hr.acr_form_items i ON i.template_id = a.template_id
     WHERE a.id = p_acr_id
  ),
  fin AS (
    SELECT it.max_marks_x100,
           coalesce((SELECT s.marks_x100 FROM hr.acr_item_scores s
                      WHERE s.acr_id = p_acr_id AND s.item_id = it.id AND s.entered_by = 'hr'),
                    (SELECT s.marks_x100 FROM hr.acr_item_scores s
                      WHERE s.acr_id = p_acr_id AND s.item_id = it.id AND s.entered_by = 'countersigner'),
                    (SELECT s.marks_x100 FROM hr.acr_item_scores s
                      WHERE s.acr_id = p_acr_id AND s.item_id = it.id AND s.entered_by = 'rater'),
                    0) AS mark
      FROM items it
  )
  SELECT CASE WHEN sum(fin.max_marks_x100) > 0
              THEN ((2 * sum(fin.mark)::bigint * 10000 + sum(fin.max_marks_x100)::bigint)
                    / (2 * sum(fin.max_marks_x100)::bigint))::int
         END
    FROM fin
$$;

-- Writes total, band and adverse flag. SECURITY DEFINER (current_user = rakub_owner, so
-- the workflow trigger accepts the score columns); no EXECUTE grant.
CREATE FUNCTION hr.acr_recompute(p_acr_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_total int := hr.acr_total(p_acr_id);
  v_band  hr.acr_score_bands%ROWTYPE;
BEGIN
  SELECT * INTO v_band FROM hr.acr_band_for(v_total);
  UPDATE hr.acrs
     SET total_score_x100 = v_total, band_code = v_band.band_code, is_adverse = v_band.is_adverse
   WHERE id = p_acr_id;
END
$$;

-- =====================================================================================
-- Triggers
-- =====================================================================================

-- Items of a template used by any ACR cannot be added or changed. SECURITY DEFINER so
-- every ACR is seen; changes nothing.
CREATE FUNCTION hr.check_acr_item_lock() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM hr.acrs a
              WHERE a.template_id = NEW.template_id
                 OR (TG_OP = 'UPDATE' AND a.template_id = OLD.template_id)) THEN
    RAISE EXCEPTION 'ACR form template % is used by an ACR; its items cannot be added or changed', NEW.template_id
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_acr_item_lock BEFORE INSERT OR UPDATE ON hr.acr_form_items
  FOR EACH ROW EXECUTE FUNCTION hr.check_acr_item_lock();

-- The ACR workflow. Runs as the caller (so hr.can_see_employee follows RLS).
--   Insert: status requested, created_by = current user, active template, employee
--   visible, no times or scores.
--   Update: final/cancelled never change; rater/countersigner and score columns only
--   by rakub_owner; times only by this trigger; each actor may change only their own
--   fields; each transition by its actor (wrong actor 42501, other failures 23514).
CREATE FUNCTION hr.check_acr_workflow() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_owner    boolean := current_user = 'rakub_owner';
  v_me_emp   uuid    := hr.current_employee_id();
  v_is_emp   boolean;
  v_is_rater boolean;
  v_is_cs    boolean;
  v_is_hr    boolean;
  v_is_appr  boolean;
  v_old      jsonb;
  v_new      jsonb;
  v_changed  text[];
  v_allowed  text[] := '{}';
  v_bad      text;
  v_missing  int;
  v_band     hr.acr_score_bands%ROWTYPE;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'requested' THEN
      RAISE EXCEPTION 'A new ACR must start as requested (got %)', NEW.status
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.created_by IS DISTINCT FROM hr.current_user_id() THEN
      RAISE EXCEPTION 'created_by must be the current user'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.self_submitted_at IS NOT NULL OR NEW.rated_at IS NOT NULL OR NEW.countersigned_at IS NOT NULL
       OR NEW.marks_checked_at IS NOT NULL OR NEW.employee_response_at IS NOT NULL OR NEW.finalised_at IS NOT NULL
       OR NEW.total_score_x100 IS NOT NULL OR NEW.band_code IS NOT NULL OR NEW.is_adverse IS NOT NULL THEN
      RAISE EXCEPTION 'A new ACR cannot carry workflow times or scores'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM hr.acr_form_templates t WHERE t.id = NEW.template_id AND t.is_active) THEN
      RAISE EXCEPTION 'The ACR form template is not active'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT hr.can_see_employee(NEW.employee_id) THEN
      RAISE EXCEPTION 'The employee is not visible to you'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    RETURN NEW;
  END IF;

  IF OLD.status IN ('final', 'cancelled') THEN
    RAISE EXCEPTION 'ACR % is %; it can no longer change', OLD.id, OLD.status
      USING ERRCODE = 'check_violation';
  END IF;

  v_is_emp   := coalesce(v_me_emp = OLD.employee_id, false);
  v_is_rater := coalesce(v_me_emp = OLD.rater_employee_id, false);
  v_is_cs    := coalesce(v_me_emp = OLD.countersigner_employee_id, false);
  v_is_hr    := hr.has_permission('acr', 'edit') AND hr.can_see_employee(OLD.employee_id);
  v_is_appr  := hr.has_permission('acr', 'approve') AND hr.can_see_employee(OLD.employee_id);

  IF NEW.employee_id IS DISTINCT FROM OLD.employee_id OR NEW.created_by IS DISTINCT FROM OLD.created_by THEN
    RAISE EXCEPTION 'employee_id and created_by of an ACR cannot change'
      USING ERRCODE = 'check_violation';
  END IF;

  IF NOT v_owner THEN
    IF NEW.rater_employee_id IS DISTINCT FROM OLD.rater_employee_id
       OR NEW.countersigner_employee_id IS DISTINCT FROM OLD.countersigner_employee_id THEN
      RAISE EXCEPTION 'The rater or countersigner can be changed only through hr.replace_acr_rater'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.total_score_x100 IS DISTINCT FROM OLD.total_score_x100
       OR NEW.band_code IS DISTINCT FROM OLD.band_code
       OR NEW.is_adverse IS DISTINCT FROM OLD.is_adverse
       OR NEW.self_submitted_at IS DISTINCT FROM OLD.self_submitted_at
       OR NEW.rated_at IS DISTINCT FROM OLD.rated_at
       OR NEW.countersigned_at IS DISTINCT FROM OLD.countersigned_at
       OR NEW.marks_checked_at IS DISTINCT FROM OLD.marks_checked_at
       OR NEW.employee_response_at IS DISTINCT FROM OLD.employee_response_at
       OR NEW.finalised_at IS DISTINCT FROM OLD.finalised_at THEN
      RAISE EXCEPTION 'Scores and workflow times are set by the system only'
        USING ERRCODE = 'check_violation';
    END IF;

    -- Each actor may change only their own fields.
    v_old := to_jsonb(OLD);
    v_new := to_jsonb(NEW);
    SELECT array_agg(n.key) INTO v_changed
      FROM jsonb_each(v_new) AS n (key, value)
     WHERE (v_old -> n.key) IS DISTINCT FROM n.value
       AND n.key NOT IN ('status', 'updated_at');
    IF v_is_emp AND OLD.status = 'requested' THEN
      v_allowed := v_allowed || ARRAY['self_data'];
    END IF;
    IF v_is_emp AND OLD.status = 'marks_checked' AND NEW.status IN ('accepted', 'disputed') THEN
      v_allowed := v_allowed || ARRAY['employee_response_note'];
    END IF;
    IF v_is_rater AND OLD.status = 'self_submitted' THEN
      v_allowed := v_allowed || ARRAY['rater_comment'];
    END IF;
    IF v_is_cs AND OLD.status = 'rated' THEN
      v_allowed := v_allowed || ARRAY['countersigner_comment'];
    END IF;
    IF v_is_hr THEN
      v_allowed := v_allowed || ARRAY['acr_year', 'period_from', 'period_to', 'office_id', 'due_date'];
      IF OLD.status = 'requested' THEN
        v_allowed := v_allowed || ARRAY['template_id'];
      END IF;
    END IF;
    SELECT c INTO v_bad FROM unnest(coalesce(v_changed, '{}')) AS c WHERE NOT c = ANY (v_allowed) LIMIT 1;
    IF v_bad IS NOT NULL THEN
      RAISE EXCEPTION 'You may not change % of this ACR at status %', v_bad, OLD.status
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  END IF;

  IF NEW.status IS DISTINCT FROM OLD.status THEN
    CASE OLD.status || '>' || NEW.status
      WHEN 'requested>self_submitted' THEN
        IF NOT v_is_emp THEN
          RAISE EXCEPTION 'Only the employee can submit the self part'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
        NEW.self_submitted_at := now();

      WHEN 'requested>cancelled' THEN
        IF NOT v_is_hr THEN
          RAISE EXCEPTION 'Only HR (edit on acr) can cancel an ACR'
            USING ERRCODE = 'insufficient_privilege';
        END IF;

      WHEN 'self_submitted>rated' THEN
        IF NOT v_is_rater THEN
          RAISE EXCEPTION 'Only the rater can rate this ACR'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
        SELECT count(*) INTO v_missing
          FROM hr.acr_form_items i
         WHERE i.template_id = OLD.template_id
           AND NOT EXISTS (SELECT 1 FROM hr.acr_item_scores s
                            WHERE s.acr_id = OLD.id AND s.item_id = i.id AND s.entered_by = 'rater');
        IF v_missing > 0 THEN
          RAISE EXCEPTION 'The rater has not marked % item(s)', v_missing
            USING ERRCODE = 'check_violation';
        END IF;
        NEW.rated_at := now();

      WHEN 'rated>countersigned' THEN
        IF OLD.countersigner_employee_id IS NULL THEN
          RAISE EXCEPTION 'This ACR has no countersigner'
            USING ERRCODE = 'check_violation';
        END IF;
        IF NOT v_is_cs THEN
          RAISE EXCEPTION 'Only the countersigner can countersign this ACR'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
        SELECT count(*) INTO v_missing
          FROM hr.acr_form_items i
         WHERE i.template_id = OLD.template_id
           AND NOT EXISTS (SELECT 1 FROM hr.acr_item_scores s
                            WHERE s.acr_id = OLD.id AND s.item_id = i.id AND s.entered_by = 'countersigner');
        IF v_missing > 0 THEN
          RAISE EXCEPTION 'The countersigner has not marked % item(s)', v_missing
            USING ERRCODE = 'check_violation';
        END IF;
        NEW.countersigned_at := now();

      WHEN 'rated>marks_checked', 'countersigned>marks_checked', 'disputed>marks_checked' THEN
        IF OLD.status = 'rated' AND OLD.countersigner_employee_id IS NOT NULL THEN
          RAISE EXCEPTION 'This ACR has a countersigner; it must be countersigned before the marks check'
            USING ERRCODE = 'check_violation';
        END IF;
        IF NOT v_is_hr THEN
          RAISE EXCEPTION 'Only HR (edit on acr) can check the marks'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
        NEW.marks_checked_at := now();
        NEW.total_score_x100 := hr.acr_total(OLD.id);
        SELECT * INTO v_band FROM hr.acr_band_for(NEW.total_score_x100);
        NEW.band_code  := v_band.band_code;
        NEW.is_adverse := v_band.is_adverse;

      WHEN 'marks_checked>accepted' THEN
        IF NOT v_is_emp THEN
          RAISE EXCEPTION 'Only the employee can accept the ACR'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
        NEW.employee_response_at := now();

      WHEN 'marks_checked>disputed' THEN
        IF NOT v_is_emp THEN
          RAISE EXCEPTION 'Only the employee can dispute the ACR'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
        IF NEW.employee_response_note IS NULL OR btrim(NEW.employee_response_note) = '' THEN
          RAISE EXCEPTION 'A dispute needs employee_response_note'
            USING ERRCODE = 'check_violation';
        END IF;
        NEW.employee_response_at := now();

      WHEN 'accepted>final' THEN
        IF NOT v_is_appr THEN
          RAISE EXCEPTION 'Only HR with approve on acr can finalise an ACR'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
        NEW.finalised_at := now();

      ELSE
        RAISE EXCEPTION 'Status of ACR % cannot change from % to %', OLD.id, OLD.status, NEW.status
          USING ERRCODE = 'check_violation';
    END CASE;
  END IF;

  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_acr_workflow BEFORE INSERT OR UPDATE ON hr.acrs
  FOR EACH ROW EXECUTE FUNCTION hr.check_acr_workflow();

-- Item score rules. Runs as the caller.
CREATE FUNCTION hr.check_acr_item_score() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_acr      hr.acrs%ROWTYPE;
  v_me_emp   uuid := hr.current_employee_id();
  v_template uuid;
  v_max      int;
BEGIN
  IF TG_OP = 'UPDATE'
     AND (NEW.acr_id IS DISTINCT FROM OLD.acr_id OR NEW.item_id IS DISTINCT FROM OLD.item_id
          OR NEW.entered_by IS DISTINCT FROM OLD.entered_by) THEN
    RAISE EXCEPTION 'acr_id, item_id and entered_by of a score row cannot change'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_acr FROM hr.acrs WHERE id = NEW.acr_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ACR % not found or not visible', NEW.acr_id
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  SELECT i.template_id, i.max_marks_x100 INTO v_template, v_max
    FROM hr.acr_form_items i WHERE i.id = NEW.item_id;
  IF v_template IS DISTINCT FROM v_acr.template_id THEN
    RAISE EXCEPTION 'The item does not belong to this ACR''s form template'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.marks_x100 > v_max THEN
    RAISE EXCEPTION 'Marks % exceed the item maximum %', NEW.marks_x100, v_max
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.entered_by = 'rater' THEN
    IF NOT coalesce(v_me_emp = v_acr.rater_employee_id, false) THEN
      RAISE EXCEPTION 'Only the rater can enter rater marks'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF v_acr.status <> 'self_submitted' THEN
      RAISE EXCEPTION 'Rater marks can be entered only while the ACR is self_submitted (it is %)', v_acr.status
        USING ERRCODE = 'check_violation';
    END IF;
  ELSIF NEW.entered_by = 'countersigner' THEN
    IF NOT coalesce(v_me_emp = v_acr.countersigner_employee_id, false) THEN
      RAISE EXCEPTION 'Only the countersigner can enter countersigner marks'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF v_acr.status <> 'rated' THEN
      RAISE EXCEPTION 'Countersigner marks can be entered only while the ACR is rated (it is %)', v_acr.status
        USING ERRCODE = 'check_violation';
    END IF;
  ELSE
    IF NOT (hr.has_permission('acr', 'edit') AND hr.can_see_employee(v_acr.employee_id)) THEN
      RAISE EXCEPTION 'Only HR (edit on acr) can enter HR corrections'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF v_acr.status NOT IN ('rated', 'countersigned', 'marks_checked', 'disputed') THEN
      RAISE EXCEPTION 'HR corrections are allowed only while the ACR is rated, countersigned, marks_checked or disputed (it is %)', v_acr.status
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.reason IS NULL OR btrim(NEW.reason) = '' THEN
      RAISE EXCEPTION 'An HR correction needs a reason'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_acr_score_rules BEFORE INSERT OR UPDATE ON hr.acr_item_scores
  FOR EACH ROW EXECUTE FUNCTION hr.check_acr_item_score();

-- An HR correction while the ACR is marks_checked recomputes its score at once.
CREATE FUNCTION hr.acr_score_recompute() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
BEGIN
  IF (SELECT a.status FROM hr.acrs a WHERE a.id = NEW.acr_id) = 'marks_checked' THEN
    PERFORM hr.acr_recompute(NEW.acr_id);
  END IF;
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_acr_score_recompute AFTER INSERT OR UPDATE ON hr.acr_item_scores
  FOR EACH ROW WHEN (NEW.entered_by = 'hr')
  EXECUTE FUNCTION hr.acr_score_recompute();

-- =====================================================================================
-- E. Rater replacement
-- =====================================================================================

-- HR only (edit on acr and the employee's office in scope). The rater may be replaced
-- while requested or self_submitted; the countersigner until countersigned. Writes the
-- change row, then updates the ACR (accepted by the workflow trigger because this runs
-- as rakub_owner).
CREATE FUNCTION hr.replace_acr_rater(p_acr_id uuid, p_role text, p_new_employee_id uuid, p_reason text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_acr    hr.acrs%ROWTYPE;
  v_office uuid;
  v_old    uuid;
BEGIN
  IF p_role IS NULL OR p_role NOT IN ('rater', 'countersigner') THEN
    RAISE EXCEPTION 'p_role must be rater or countersigner'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF p_reason IS NULL OR btrim(p_reason) = '' THEN
    RAISE EXCEPTION 'A rater change needs a reason'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_acr FROM hr.acrs WHERE id = p_acr_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ACR % does not exist', p_acr_id
      USING ERRCODE = 'no_data_found';
  END IF;
  SELECT COALESCE(e.current_office_id, e.appointed_office_id) INTO v_office
    FROM hr.employees e WHERE e.id = v_acr.employee_id;
  IF NOT (hr.has_permission('acr', 'edit') AND hr.can_see_office(v_office)) THEN
    RAISE EXCEPTION 'Replacing a rater needs edit on acr and the employee in your scope'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_role = 'rater' THEN
    IF v_acr.status NOT IN ('requested', 'self_submitted') THEN
      RAISE EXCEPTION 'The rater can be replaced only before rating (ACR is %)', v_acr.status
        USING ERRCODE = 'check_violation';
    END IF;
    v_old := v_acr.rater_employee_id;
  ELSE
    IF v_acr.status NOT IN ('requested', 'self_submitted', 'rated') THEN
      RAISE EXCEPTION 'The countersigner can be replaced only before countersigning (ACR is %)', v_acr.status
        USING ERRCODE = 'check_violation';
    END IF;
    v_old := v_acr.countersigner_employee_id;
  END IF;

  INSERT INTO hr.acr_rater_changes (acr_id, role, old_employee_id, new_employee_id, reason)
  VALUES (p_acr_id, p_role, v_old, p_new_employee_id, p_reason);

  IF p_role = 'rater' THEN
    UPDATE hr.acrs SET rater_employee_id = p_new_employee_id WHERE id = p_acr_id;
  ELSE
    UPDATE hr.acrs SET countersigner_employee_id = p_new_employee_id WHERE id = p_acr_id;
  END IF;
END
$$;

-- =====================================================================================
-- Views (security invoker)
-- =====================================================================================

CREATE VIEW hr.v_acr_template_totals WITH (security_invoker = true) AS
SELECT t.id                                AS template_id,
       t.template_code,
       t.category,
       t.version,
       t.is_active,
       count(i.id)::int                    AS item_count,
       coalesce(sum(i.max_marks_x100), 0)::int AS total_max_x100
  FROM hr.acr_form_templates t
  LEFT JOIN hr.acr_form_items i ON i.template_id = t.id
 GROUP BY t.id, t.template_code, t.category, t.version, t.is_active;

-- Score columns are NULL for the viewer's own ACR before marks_checked.
CREATE VIEW hr.v_acr_status WITH (security_invoker = true) AS
SELECT a.id                         AS acr_id,
       a.employee_id,
       e.employee_no,
       en.name_en                   AS employee_name_en,
       a.acr_year,
       a.period_from,
       a.period_to,
       t.category,
       a.rater_employee_id,
       rn.name_en                   AS rater_name_en,
       a.countersigner_employee_id,
       cn.name_en                   AS countersigner_name_en,
       a.status,
       a.due_date,
       CASE WHEN a.status NOT IN ('final', 'cancelled') AND current_date > a.due_date
            THEN current_date - a.due_date ELSE 0 END AS days_overdue,
       CASE WHEN m.masked THEN NULL ELSE a.total_score_x100 END AS total_score_x100,
       CASE WHEN m.masked THEN NULL ELSE a.band_code END        AS band_code,
       CASE WHEN m.masked THEN NULL ELSE a.is_adverse END       AS is_adverse
  FROM hr.acrs a
  JOIN hr.employees e ON e.id = a.employee_id
  JOIN hr.acr_form_templates t ON t.id = a.template_id
  CROSS JOIN LATERAL (
    SELECT (a.employee_id = hr.current_employee_id()
            AND a.status IN ('requested', 'self_submitted', 'rated', 'countersigned')) IS TRUE AS masked
  ) m
  LEFT JOIN hr.employee_names en
         ON en.employee_id = a.employee_id
        AND en.effective_from <= current_date
        AND (en.effective_to IS NULL OR current_date < en.effective_to)
  LEFT JOIN hr.employee_names rn
         ON rn.employee_id = a.rater_employee_id
        AND rn.effective_from <= current_date
        AND (rn.effective_to IS NULL OR current_date < rn.effective_to)
  LEFT JOIN hr.employee_names cn
         ON cn.employee_id = a.countersigner_employee_id
        AND cn.effective_from <= current_date
        AND (cn.effective_to IS NULL OR current_date < cn.effective_to);

CREATE VIEW hr.v_acr_not_filled WITH (security_invoker = true) AS
SELECT * FROM hr.v_acr_status
 WHERE status = 'requested' AND due_date < current_date;

CREATE VIEW hr.v_acr_evaluation_due WITH (security_invoker = true) AS
SELECT s.acr_id, s.employee_id, s.employee_no, s.employee_name_en, s.acr_year, s.status, s.due_date,
       s.days_overdue,
       'rater'::text           AS waiting_for_role,
       s.rater_employee_id     AS waiting_for_employee_id,
       s.rater_name_en         AS waiting_for_name_en
  FROM hr.v_acr_status s
 WHERE s.status = 'self_submitted'
UNION ALL
SELECT s.acr_id, s.employee_id, s.employee_no, s.employee_name_en, s.acr_year, s.status, s.due_date,
       s.days_overdue,
       'countersigner',
       s.countersigner_employee_id,
       s.countersigner_name_en
  FROM hr.v_acr_status s
 WHERE s.status = 'rated' AND s.countersigner_employee_id IS NOT NULL;

CREATE VIEW hr.v_acr_without_rating WITH (security_invoker = true) AS
SELECT s.acr_id, s.employee_id, s.employee_no, s.employee_name_en, s.acr_year, s.period_from,
       s.period_to, s.category, s.rater_employee_id, s.rater_name_en,
       s.countersigner_employee_id, s.countersigner_name_en, s.status, s.due_date, s.days_overdue
  FROM hr.v_acr_status s;

-- =====================================================================================
-- H. Promotion feed
-- =====================================================================================

-- Average of final ACR scores over the p_years full calendar years before p_as_of's
-- year (p_as_of 2026-06-01, 5 years -> 2021..2025). Several ACRs in a year are weighted
-- by days covered. Rounded half up; integer arithmetic only.
CREATE FUNCTION hr.acr_average(p_employee_id uuid, p_as_of date, p_years integer DEFAULT NULL)
RETURNS TABLE (avg_x100 integer, years_found integer, years_needed integer)
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  WITH params AS (
    SELECT coalesce(p_years, hr.param('acr_years_for_promotion')::int) AS n,
           extract(year FROM p_as_of)::int AS y
  ),
  yearly AS (
    -- sum(bigint) returns numeric: cast back to bigint so the division stays integer.
    SELECT a.acr_year,
           (2 * sum(a.total_score_x100::bigint * (a.period_to - a.period_from + 1))::bigint
              + sum(a.period_to - a.period_from + 1)::bigint)
           / (2 * sum(a.period_to - a.period_from + 1)::bigint) AS year_avg
      FROM hr.acrs a CROSS JOIN params p
     WHERE a.employee_id = p_employee_id
       AND a.status = 'final'
       AND a.total_score_x100 IS NOT NULL
       AND a.acr_year BETWEEN p.y - p.n AND p.y - 1
     GROUP BY a.acr_year
  )
  SELECT CASE WHEN count(*) > 0
              THEN ((2 * sum(yearly.year_avg)::bigint + count(*)) / (2 * count(*)))::int END,
         count(*)::int,
         (SELECT params.n FROM params)
    FROM yearly
$$;

ALTER TABLE hr.promotion_candidates
  ADD COLUMN acr_avg_x100    INTEGER  NULL,
  ADD COLUMN acr_years_found SMALLINT NULL,
  ADD COLUMN has_full_acr    BOOLEAN  NULL;

-- As in 010 (eligibility and seniority unchanged), plus: every candidate of the cycle
-- gets the ACR average as of eligibility_date.
CREATE OR REPLACE FUNCTION hr.build_promotion_candidates(p_cycle_id uuid) RETURNS integer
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

  -- ACR average for every candidate of the cycle, as of the eligibility date.
  UPDATE hr.promotion_candidates pc
     SET (acr_avg_x100, acr_years_found, has_full_acr) =
         (SELECT x.avg_x100, x.years_found, x.years_found >= x.years_needed
            FROM hr.acr_average(pc.employee_id, v_cycle.eligibility_date) x)
   WHERE pc.cycle_id = p_cycle_id;

  RETURN v_added;
END
$$;

-- =====================================================================================
-- Row-level security
-- =====================================================================================

ALTER TABLE hr.acr_form_templates ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.acr_form_templates FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.acr_form_items     ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.acr_form_items     FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.acr_score_bands    ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.acr_score_bands    FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.acrs               ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.acrs               FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.acr_item_scores    ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.acr_item_scores    FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.acr_rater_changes  ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.acr_rater_changes  FORCE ROW LEVEL SECURITY;

CREATE POLICY owner_all ON hr.acr_form_templates FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.acr_form_items     FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.acr_score_bands    FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.acrs               FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.acr_item_scores    FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.acr_rater_changes  FOR ALL TO rakub_owner USING (true) WITH CHECK (true);

-- Templates, items, bands: readable by everyone signed in; writes need edit on acr.
CREATE POLICY acr_form_templates_select ON hr.acr_form_templates FOR SELECT TO rakub_app, rakub_report
  USING (true);
CREATE POLICY acr_form_templates_insert ON hr.acr_form_templates FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('acr', 'edit')));
CREATE POLICY acr_form_templates_update ON hr.acr_form_templates FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('acr', 'edit'))) WITH CHECK ((SELECT hr.has_permission('acr', 'edit')));

CREATE POLICY acr_form_items_select ON hr.acr_form_items FOR SELECT TO rakub_app, rakub_report
  USING (true);
CREATE POLICY acr_form_items_insert ON hr.acr_form_items FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('acr', 'edit')));
CREATE POLICY acr_form_items_update ON hr.acr_form_items FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('acr', 'edit'))) WITH CHECK ((SELECT hr.has_permission('acr', 'edit')));

CREATE POLICY acr_score_bands_select ON hr.acr_score_bands FOR SELECT TO rakub_app, rakub_report
  USING (true);
CREATE POLICY acr_score_bands_insert ON hr.acr_score_bands FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('acr', 'edit')));
CREATE POLICY acr_score_bands_update ON hr.acr_score_bands FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('acr', 'edit'))) WITH CHECK ((SELECT hr.has_permission('acr', 'edit')));

-- ACRs: HR (view + employee visible) or the employee, rater or countersigner.
CREATE POLICY acrs_select ON hr.acrs FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('acr', 'view')) AND hr.can_see_employee(employee_id))
         OR employee_id = (SELECT hr.current_employee_id())
         OR rater_employee_id = (SELECT hr.current_employee_id())
         OR countersigner_employee_id = (SELECT hr.current_employee_id()));
CREATE POLICY acrs_insert ON hr.acrs FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('acr', 'create')) AND hr.can_see_employee(employee_id));
CREATE POLICY acrs_update ON hr.acrs FOR UPDATE TO rakub_app, rakub_report
  USING ((((SELECT hr.has_permission('acr', 'edit')) OR (SELECT hr.has_permission('acr', 'approve')))
          AND hr.can_see_employee(employee_id))
         OR employee_id = (SELECT hr.current_employee_id())
         OR rater_employee_id = (SELECT hr.current_employee_id())
         OR countersigner_employee_id = (SELECT hr.current_employee_id()))
  WITH CHECK ((((SELECT hr.has_permission('acr', 'edit')) OR (SELECT hr.has_permission('acr', 'approve')))
               AND hr.can_see_employee(employee_id))
              OR employee_id = (SELECT hr.current_employee_id())
              OR rater_employee_id = (SELECT hr.current_employee_id())
              OR countersigner_employee_id = (SELECT hr.current_employee_id()));

-- Item scores: HR, the rater or countersigner of the ACR; the employee only from
-- marks_checked on. Writes: HR (edit), the rater or the countersigner (the trigger
-- decides which rows each may write).
CREATE POLICY acr_item_scores_select ON hr.acr_item_scores FOR SELECT TO rakub_app, rakub_report
  USING (EXISTS (SELECT 1 FROM hr.acrs a
                  WHERE a.id = acr_item_scores.acr_id
                    AND (((SELECT hr.has_permission('acr', 'view')) AND hr.can_see_employee(a.employee_id))
                         OR a.rater_employee_id = (SELECT hr.current_employee_id())
                         OR a.countersigner_employee_id = (SELECT hr.current_employee_id())
                         OR (a.employee_id = (SELECT hr.current_employee_id())
                             AND a.status IN ('marks_checked', 'accepted', 'disputed', 'final')))));
CREATE POLICY acr_item_scores_insert ON hr.acr_item_scores FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (EXISTS (SELECT 1 FROM hr.acrs a
                       WHERE a.id = acr_item_scores.acr_id
                         AND (((SELECT hr.has_permission('acr', 'edit')) AND hr.can_see_employee(a.employee_id))
                              OR a.rater_employee_id = (SELECT hr.current_employee_id())
                              OR a.countersigner_employee_id = (SELECT hr.current_employee_id()))));
CREATE POLICY acr_item_scores_update ON hr.acr_item_scores FOR UPDATE TO rakub_app, rakub_report
  USING (EXISTS (SELECT 1 FROM hr.acrs a
                  WHERE a.id = acr_item_scores.acr_id
                    AND (((SELECT hr.has_permission('acr', 'edit')) AND hr.can_see_employee(a.employee_id))
                         OR a.rater_employee_id = (SELECT hr.current_employee_id())
                         OR a.countersigner_employee_id = (SELECT hr.current_employee_id()))))
  WITH CHECK (EXISTS (SELECT 1 FROM hr.acrs a
                       WHERE a.id = acr_item_scores.acr_id
                         AND (((SELECT hr.has_permission('acr', 'edit')) AND hr.can_see_employee(a.employee_id))
                              OR a.rater_employee_id = (SELECT hr.current_employee_id())
                              OR a.countersigner_employee_id = (SELECT hr.current_employee_id()))));

-- Rater changes: readable by HR who can see the ACR's employee; written only by
-- hr.replace_acr_rater (no INSERT/UPDATE privilege for rakub_app).
CREATE POLICY acr_rater_changes_select ON hr.acr_rater_changes FOR SELECT TO rakub_app, rakub_report
  USING (EXISTS (SELECT 1 FROM hr.acrs a
                  WHERE a.id = acr_rater_changes.acr_id
                    AND (SELECT hr.has_permission('acr', 'view'))
                    AND hr.can_see_employee(a.employee_id)));

-- =====================================================================================
-- Grants
-- =====================================================================================

REVOKE INSERT, UPDATE ON hr.acr_rater_changes FROM rakub_app;

-- Default privileges gave rakub_app INSERT and UPDATE on the views too; they are read-only.
REVOKE INSERT, UPDATE ON hr.v_acr_template_totals, hr.v_acr_status, hr.v_acr_not_filled,
                         hr.v_acr_evaluation_due, hr.v_acr_without_rating FROM rakub_app;
GRANT SELECT ON hr.v_acr_template_totals, hr.v_acr_status, hr.v_acr_not_filled,
                hr.v_acr_evaluation_due, hr.v_acr_without_rating TO rakub_app, rakub_report;

GRANT EXECUTE ON FUNCTION hr.acr_band_for(integer)                 TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.acr_average(uuid, date, integer)      TO rakub_app, rakub_report;
-- hr.acr_total runs as the caller (RLS limits what it sees); the workflow trigger calls it.
GRANT EXECUTE ON FUNCTION hr.acr_total(uuid)                       TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.replace_acr_rater(uuid, text, uuid, text) TO rakub_app;
-- hr.acr_recompute and the trigger functions: no grants.

SELECT hr.assert_rls_conventions();

COMMIT;

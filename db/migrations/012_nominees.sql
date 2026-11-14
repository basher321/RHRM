-- 012_nominees.sql  (specs/11_db_nominees.md; numbered 012 because 011 is 011_acr)
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- Nominees (M08): benefit schemes, dated nominee declarations per employee and scheme
-- with the draft -> submitted -> verified / rejected workflow, superseding of the
-- previous verified declaration, nominees with shares in basis points, encrypted
-- nominee ID numbers, and the summary and missing-nominee views.
-- Starter rows: db/seed/011_nominee_schemes.sql.
--
-- History periods are '[)' (CLAUDE.md): when a newer declaration is verified, the old
-- one gets effective_to = new effective_from, so its last day is the day before.
--
-- Actors are recognised by identity:
--   own      - the employee linked to the current user (hr.current_employee_id());
--   maker    - nominees 'create' (insert) or 'edit' (update) and the employee visible;
--   approver - nominees 'approve' and the employee visible, and not the submitter;
--   system   - current_user = rakub_owner, i.e. inside hr.supersede_nominee_declarations.
-- verified -> superseded is allowed only for the system.
-- Trigger order on hr.nominee_declarations (BEFORE triggers fire in name order):
--   trg_20_nominee_declaration (workflow, as the caller) -> trg_30_nominee_supersede
--   (SECURITY DEFINER, ends the previous verified declaration on verify).
--
-- RLS recursion: nominees -> nominee_declarations -> hr.can_see_employee /
-- hr.current_employee_id -> employees and app_users. Nothing reads back into the
-- nominee tables.

BEGIN;

-- =====================================================================================
-- A. Schemes (master)
-- =====================================================================================

CREATE TABLE hr.nominee_schemes (
  id                  uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  scheme_code         TEXT        NOT NULL UNIQUE,
  name_en             TEXT        NOT NULL,
  name_bn             TEXT        NULL,
  required_for_active BOOLEAN     NOT NULL DEFAULT false,
  is_active           BOOLEAN     NOT NULL DEFAULT true,
  sort_order          SMALLINT    NOT NULL DEFAULT 100,
  created_at          timestamptz NOT NULL DEFAULT now(),
  updated_at          timestamptz NOT NULL DEFAULT now()
);
SELECT hr.attach_standard_triggers('hr.nominee_schemes');

-- =====================================================================================
-- B. Declarations
-- =====================================================================================

CREATE TABLE hr.nominee_declarations (
  id                      uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id             uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  scheme_id               uuid        NOT NULL REFERENCES hr.nominee_schemes (id) ON DELETE RESTRICT,
  declaration_date        DATE        NOT NULL,
  effective_from          DATE        NOT NULL,
  effective_to            DATE        NULL,
  signed_form_document_id uuid        NULL REFERENCES hr.documents (id) ON DELETE RESTRICT,
  status                  TEXT        NOT NULL DEFAULT 'draft'
                            CHECK (status IN ('draft', 'submitted', 'verified', 'rejected', 'superseded')),
  submitted_by            uuid        NULL,
  submitted_at            timestamptz NULL,
  verified_by             uuid        NULL,
  verified_at             timestamptz NULL,
  reject_reason           TEXT        NULL,
  remarks                 TEXT        NULL,
  created_at              timestamptz NOT NULL DEFAULT now(),
  updated_at              timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT nominee_declarations_effective_from_ck CHECK (effective_from >= declaration_date),
  CONSTRAINT nominee_declarations_reject_reason_ck
    CHECK (status <> 'rejected' OR reject_reason IS NOT NULL),
  -- Verified and superseded periods of one employee and scheme never overlap.
  CONSTRAINT nominee_declarations_no_overlap EXCLUDE USING gist
    (employee_id WITH =, scheme_id WITH =, daterange(effective_from, effective_to, '[)') WITH &&)
    WHERE (status IN ('verified', 'superseded'))
);
-- Spec index; also serves the employee_id foreign key.
CREATE INDEX nominee_declarations_employee_scheme_idx ON hr.nominee_declarations (employee_id, scheme_id);
-- Remaining foreign keys (CLAUDE.md: index every foreign key).
CREATE INDEX nominee_declarations_scheme_id_idx ON hr.nominee_declarations (scheme_id);
CREATE INDEX nominee_declarations_signed_form_document_id_idx
  ON hr.nominee_declarations (signed_form_document_id);
SELECT hr.attach_standard_triggers('hr.nominee_declarations');

-- =====================================================================================
-- C. Nominees
-- =====================================================================================

CREATE TABLE hr.nominees (
  id                uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  declaration_id    uuid        NOT NULL REFERENCES hr.nominee_declarations (id) ON DELETE RESTRICT,
  name_en           TEXT        NOT NULL,
  name_bn           TEXT        NULL,
  relation          TEXT        NOT NULL
                      CHECK (relation IN ('wife', 'husband', 'son', 'daughter', 'father', 'mother',
                                          'brother', 'sister', 'grandson', 'granddaughter', 'other')),
  relation_other    TEXT        NULL,
  date_of_birth     DATE        NOT NULL,
  share_bps         INTEGER     NOT NULL CHECK (share_bps > 0 AND share_bps <= 10000),
  id_kind           TEXT        NOT NULL
                      CHECK (id_kind IN ('nid', 'birth_certificate', 'ssc', 'passport', 'none')),
  id_number_enc     BYTEA       NULL,
  id_last4          CHAR(4)     NULL,
  guardian_name     TEXT        NULL,
  guardian_relation TEXT        NULL,
  address           TEXT        NULL,
  mobile            TEXT        NULL,
  photo_document_id uuid        NULL REFERENCES hr.documents (id) ON DELETE RESTRICT,
  id_document_id    uuid        NULL REFERENCES hr.documents (id) ON DELETE RESTRICT,
  comments          TEXT        NULL,
  sort_order        SMALLINT    NOT NULL DEFAULT 1,
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT nominees_relation_other_ck CHECK ((relation = 'other') = (relation_other IS NOT NULL))
);
-- Spec index; also serves the declaration_id foreign key.
CREATE INDEX nominees_declaration_id_idx    ON hr.nominees (declaration_id);
CREATE INDEX nominees_photo_document_id_idx ON hr.nominees (photo_document_id);
CREATE INDEX nominees_id_document_id_idx    ON hr.nominees (id_document_id);
SELECT hr.attach_standard_triggers('hr.nominees');

-- =====================================================================================
-- Superseding (SECURITY DEFINER; called by the declaration trigger on verify)
-- =====================================================================================

-- Ends every earlier open verified declaration of the same employee and scheme the day
-- before the new one starts ('[)': effective_to = new effective_from) and marks it
-- superseded. Checks the caller first: nominees 'approve' and the employee's office in
-- scope (hr.can_see_employee would see every row here, as rakub_owner).
CREATE FUNCTION hr.supersede_nominee_declarations(p_new_id uuid) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_new    hr.nominee_declarations%ROWTYPE;
  v_office uuid;
  v_rows   integer;
BEGIN
  SELECT * INTO v_new FROM hr.nominee_declarations WHERE id = p_new_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Nominee declaration % does not exist', p_new_id
      USING ERRCODE = 'no_data_found';
  END IF;
  SELECT COALESCE(e.current_office_id, e.appointed_office_id) INTO v_office
    FROM hr.employees e WHERE e.id = v_new.employee_id;
  IF NOT (hr.has_permission('nominees', 'approve') AND hr.can_see_office(v_office)) THEN
    RAISE EXCEPTION 'Superseding nominee declarations needs approve on nominees and the employee in your scope'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  UPDATE hr.nominee_declarations d
     SET status = 'superseded', effective_to = v_new.effective_from
   WHERE d.employee_id = v_new.employee_id
     AND d.scheme_id = v_new.scheme_id
     AND d.status = 'verified'
     AND d.effective_to IS NULL
     AND d.effective_from < v_new.effective_from
     AND d.id <> v_new.id;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  RETURN v_rows;
END
$$;

-- =====================================================================================
-- Declaration workflow trigger (runs as the caller)
-- =====================================================================================

CREATE FUNCTION hr.check_nominee_declaration() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system   boolean := current_user = 'rakub_owner';
  v_me       uuid    := hr.current_user_id();
  v_own      boolean;
  v_visible  boolean;
  v_changed  text[];
  v_allowed  text[];
  v_count    integer;
  v_total    bigint;
BEGIN
  v_own     := coalesce(hr.current_employee_id() = NEW.employee_id, false);
  v_visible := hr.can_see_employee(NEW.employee_id);

  -- Insert ------------------------------------------------------------------------------
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'draft' THEN
      RAISE EXCEPTION 'A new nominee declaration must start as draft (got %)', NEW.status
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.submitted_by IS NOT NULL OR NEW.submitted_at IS NOT NULL
       OR NEW.verified_by IS NOT NULL OR NEW.verified_at IS NOT NULL
       OR NEW.reject_reason IS NOT NULL OR NEW.effective_to IS NOT NULL THEN
      RAISE EXCEPTION 'A new nominee declaration cannot carry submit, verify, reject or end data'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT (v_own OR (hr.has_permission('nominees', 'create') AND v_visible)) THEN
      RAISE EXCEPTION 'Creating a nominee declaration needs create on nominees and the employee visible, or your own record'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF EXISTS (SELECT 1 FROM hr.nominee_declarations d
                WHERE d.employee_id = NEW.employee_id AND d.scheme_id = NEW.scheme_id
                  AND d.status = 'verified' AND d.effective_to IS NULL
                  AND d.effective_from >= NEW.effective_from) THEN
      RAISE EXCEPTION 'A new nominee declaration must start after the current verified one'
        USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
  END IF;

  -- Update ------------------------------------------------------------------------------
  IF NEW.employee_id IS DISTINCT FROM OLD.employee_id OR NEW.scheme_id IS DISTINCT FROM OLD.scheme_id THEN
    RAISE EXCEPTION 'employee_id and scheme_id of a nominee declaration cannot change'
      USING ERRCODE = 'check_violation';
  END IF;
  IF OLD.status IN ('rejected', 'superseded') THEN
    RAISE EXCEPTION 'Nominee declaration % is %; it can no longer change', OLD.id, OLD.status
      USING ERRCODE = 'check_violation';
  END IF;

  -- Columns that may change in each case (besides updated_at).
  IF NEW.status = OLD.status THEN
    IF OLD.status <> 'draft' THEN
      v_allowed := '{}';                               -- submitted and verified are locked
    ELSE
      v_allowed := ARRAY['declaration_date', 'effective_from', 'signed_form_document_id', 'remarks'];
    END IF;
  ELSIF OLD.status = 'draft' AND NEW.status = 'submitted' THEN
    v_allowed := ARRAY['status'];
  ELSIF OLD.status = 'submitted' AND NEW.status = 'verified' THEN
    v_allowed := ARRAY['status'];
  ELSIF OLD.status = 'submitted' AND NEW.status = 'rejected' THEN
    v_allowed := ARRAY['status', 'reject_reason'];
  ELSIF OLD.status = 'verified' AND NEW.status = 'superseded' THEN
    v_allowed := ARRAY['status', 'effective_to'];
  ELSE
    RAISE EXCEPTION 'A nominee declaration cannot go from % to %', OLD.status, NEW.status
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
    FROM jsonb_each(to_jsonb(NEW)) AS n (key, value)
   WHERE (to_jsonb(OLD) -> n.key) IS DISTINCT FROM n.value
     AND n.key <> 'updated_at'
     AND n.key <> ALL (v_allowed);
  IF v_changed IS NOT NULL THEN
    RAISE EXCEPTION 'Nominee declaration % (% -> %): % cannot be changed',
      OLD.id, OLD.status, NEW.status, array_to_string(v_changed, ', ')
      USING ERRCODE = 'check_violation';
  END IF;

  -- draft -> draft: edits by the employee or a maker.
  IF NEW.status = 'draft' THEN
    IF NOT (v_own OR (hr.has_permission('nominees', 'edit') AND v_visible)) THEN
      RAISE EXCEPTION 'Editing a nominee declaration needs edit on nominees and the employee visible, or your own record'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF EXISTS (SELECT 1 FROM hr.nominee_declarations d
                WHERE d.employee_id = NEW.employee_id AND d.scheme_id = NEW.scheme_id
                  AND d.status = 'verified' AND d.effective_to IS NULL
                  AND d.effective_from >= NEW.effective_from) THEN
      RAISE EXCEPTION 'A new nominee declaration must start after the current verified one'
        USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
  END IF;

  -- draft -> submitted.
  IF NEW.status = 'submitted' THEN
    IF NOT (v_own OR (hr.has_permission('nominees', 'edit') AND v_visible)) THEN
      RAISE EXCEPTION 'Submitting a nominee declaration needs edit on nominees and the employee visible, or your own record'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    SELECT count(*), coalesce(sum(n.share_bps), 0) INTO v_count, v_total
      FROM hr.nominees n WHERE n.declaration_id = NEW.id;
    IF v_count = 0 OR v_total <> 10000 THEN
      RAISE EXCEPTION 'A nominee declaration needs at least one nominee and shares totalling 10000 bps (has % nominee(s), % bps)',
        v_count, v_total
        USING ERRCODE = 'check_violation';
    END IF;
    -- The declaration date may have changed after nominees were added: re-check the
    -- under-18 rules against it.
    IF EXISTS (SELECT 1 FROM hr.nominees n
                WHERE n.declaration_id = NEW.id
                  AND n.date_of_birth > NEW.declaration_date - interval '18 years'
                  AND (coalesce(btrim(n.guardian_name), '') = '' OR coalesce(btrim(n.guardian_relation), '') = '')) THEN
      RAISE EXCEPTION 'A nominee under 18 on the declaration date needs guardian_name and guardian_relation'
        USING ERRCODE = 'check_violation';
    END IF;
    IF EXISTS (SELECT 1 FROM hr.nominees n
                WHERE n.declaration_id = NEW.id AND n.id_kind = 'none'
                  AND n.date_of_birth <= NEW.declaration_date - interval '18 years') THEN
      RAISE EXCEPTION 'id_kind none is allowed only for nominees under 18 on the declaration date'
        USING ERRCODE = 'check_violation';
    END IF;
    NEW.submitted_by := v_me;
    NEW.submitted_at := now();
    RETURN NEW;
  END IF;

  -- submitted -> verified / rejected: an approver who is not the submitter.
  IF NEW.status IN ('verified', 'rejected') THEN
    IF NOT (hr.has_permission('nominees', 'approve') AND v_visible) THEN
      RAISE EXCEPTION 'Verifying or rejecting a nominee declaration needs approve on nominees and the employee visible'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF v_me IS NOT DISTINCT FROM OLD.submitted_by THEN
      RAISE EXCEPTION 'The submitter cannot verify or reject their own nominee declaration'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.status = 'verified' THEN
      IF EXISTS (SELECT 1 FROM hr.nominee_declarations d
                  WHERE d.employee_id = NEW.employee_id AND d.scheme_id = NEW.scheme_id
                    AND d.status = 'verified' AND d.effective_to IS NULL
                    AND d.effective_from >= NEW.effective_from AND d.id <> NEW.id) THEN
        RAISE EXCEPTION 'A new nominee declaration must start after the current verified one'
          USING ERRCODE = 'check_violation';
      END IF;
      -- trg_30_nominee_supersede then ends the previous verified declaration.
      NEW.verified_by := v_me;
      NEW.verified_at := now();
    END IF;
    RETURN NEW;
  END IF;

  -- verified -> superseded: only the system (hr.supersede_nominee_declarations).
  IF NOT v_system THEN
    RAISE EXCEPTION 'A verified nominee declaration is superseded only by verifying a newer one'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_nominee_declaration BEFORE INSERT OR UPDATE ON hr.nominee_declarations
  FOR EACH ROW EXECUTE FUNCTION hr.check_nominee_declaration();

-- On submitted -> verified, after trg_20 has checked the approver: ends the previous
-- verified declaration BEFORE this row is written, so the EXCLUDE constraint never sees
-- two open verified periods. SECURITY DEFINER so it can call the ungranted
-- hr.supersede_nominee_declarations, which checks the caller's permission itself.
CREATE FUNCTION hr.nominee_supersede_on_verify() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
BEGIN
  IF OLD.status = 'submitted' AND NEW.status = 'verified' THEN
    PERFORM hr.supersede_nominee_declarations(NEW.id);
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_30_nominee_supersede BEFORE UPDATE ON hr.nominee_declarations
  FOR EACH ROW EXECUTE FUNCTION hr.nominee_supersede_on_verify();

-- =====================================================================================
-- Nominee rules trigger (runs as the caller)
-- =====================================================================================

CREATE FUNCTION hr.check_nominee_rules() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_status   text;
  v_decl     date;
  v_minor    boolean;
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.declaration_id IS DISTINCT FROM OLD.declaration_id THEN
    RAISE EXCEPTION 'declaration_id of a nominee cannot change'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT d.status, d.declaration_date INTO v_status, v_decl
    FROM hr.nominee_declarations d WHERE d.id = NEW.declaration_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Nominee declaration % does not exist or is not visible', NEW.declaration_id
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_status <> 'draft' THEN
    RAISE EXCEPTION 'Nominees can be added or changed only while the declaration is draft (it is %)', v_status
      USING ERRCODE = 'check_violation';
  END IF;

  v_minor := NEW.date_of_birth > v_decl - interval '18 years';
  IF v_minor AND (coalesce(btrim(NEW.guardian_name), '') = '' OR coalesce(btrim(NEW.guardian_relation), '') = '') THEN
    RAISE EXCEPTION 'A nominee under 18 on the declaration date needs guardian_name and guardian_relation'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.id_kind = 'none' AND NOT v_minor THEN
    RAISE EXCEPTION 'id_kind none is allowed only for nominees under 18 on the declaration date'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_nominee_rules BEFORE INSERT OR UPDATE ON hr.nominees
  FOR EACH ROW EXECUTE FUNCTION hr.check_nominee_rules();

-- =====================================================================================
-- Encrypted nominee ID numbers (run as the caller, so RLS applies)
-- =====================================================================================

-- Encrypts a nominee ID number with app.enc_key, as hr.set_employee_secret does.
-- Only while the declaration is draft (enforced by trg_20_nominee_rules). Error
-- messages never contain the value.
CREATE FUNCTION hr.set_nominee_id(p_nominee_id uuid, p_value text) RETURNS void
LANGUAGE plpgsql SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_key  text := current_setting('app.enc_key', true);
  v_kind text;
  v_rows int;
BEGIN
  IF v_key IS NULL OR v_key = '' THEN
    RAISE EXCEPTION 'set_nominee_id: app.enc_key is not set; nothing was stored'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF p_value IS NULL OR btrim(p_value) = '' THEN
    RAISE EXCEPTION 'set_nominee_id: the ID number is empty'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;

  SELECT n.id_kind INTO v_kind FROM hr.nominees n WHERE n.id = p_nominee_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'set_nominee_id: nominee % not found or not permitted', p_nominee_id
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_kind = 'nid' AND p_value !~ '^([0-9]{10}|[0-9]{13}|[0-9]{17})$' THEN
    RAISE EXCEPTION 'set_nominee_id: an NID must be 10, 13 or 17 digits'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;

  UPDATE hr.nominees
     SET id_number_enc = hr.pgp_sym_encrypt(p_value, v_key), id_last4 = right(p_value, 4)
   WHERE id = p_nominee_id;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows = 0 THEN
    RAISE EXCEPTION 'set_nominee_id: nominee % not found or not permitted', p_nominee_id
      USING ERRCODE = 'insufficient_privilege';
  END IF;
END
$$;

-- Decrypts a nominee ID number and logs the reveal (field_name 'nominee_id').
CREATE FUNCTION hr.reveal_nominee_id(p_nominee_id uuid) RETURNS text
LANGUAGE plpgsql SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_key      text;
  v_enc      bytea;
  v_employee uuid;
  v_clear    text;
BEGIN
  IF NOT (hr.has_permission('nominees', 'approve') OR hr.has_permission('nominees', 'edit')) THEN
    RAISE EXCEPTION 'reveal_nominee_id: not permitted'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT n.id_number_enc, d.employee_id INTO v_enc, v_employee
    FROM hr.nominees n
    JOIN hr.nominee_declarations d ON d.id = n.declaration_id
   WHERE n.id = p_nominee_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'reveal_nominee_id: not permitted'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_key := current_setting('app.enc_key', true);
  IF v_key IS NULL OR v_key = '' THEN
    RAISE EXCEPTION 'reveal_nominee_id: app.enc_key is not set'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF v_enc IS NULL THEN
    RETURN NULL;    -- nothing stored, nothing revealed
  END IF;

  v_clear := hr.pgp_sym_decrypt(v_enc, v_key);
  PERFORM hr.log_sensitive_reveal(v_employee, 'nominee_id');
  RETURN v_clear;
END
$$;

-- =====================================================================================
-- D. Functions and views
-- =====================================================================================

-- Nominees of the verified (or superseded) declaration whose '[)' period covers p_as_of.
CREATE FUNCTION hr.current_nominees(p_employee_id uuid, p_scheme_code text,
                                    p_as_of date DEFAULT current_date)
RETURNS SETOF hr.nominees
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  SELECT n.*
    FROM hr.nominee_declarations d
    JOIN hr.nominee_schemes s ON s.id = d.scheme_id
    JOIN hr.nominees n        ON n.declaration_id = d.id
   WHERE d.employee_id = p_employee_id
     AND s.scheme_code = p_scheme_code
     AND d.status IN ('verified', 'superseded')
     AND d.effective_from <= p_as_of
     AND (d.effective_to IS NULL OR p_as_of < d.effective_to)
   ORDER BY n.sort_order, n.name_en
$$;

-- The latest declaration per employee and scheme (by effective_from, then created_at),
-- with its nominee count and share text, e.g. '60% Wife, 40% Son'.
CREATE VIEW hr.v_nominee_summary WITH (security_invoker = true) AS
SELECT e.id              AS employee_id,
       e.employee_no,
       nm.name_en        AS employee_name_en,
       s.scheme_code,
       s.name_en         AS scheme_name_en,
       d.id              AS declaration_id,
       d.status,
       d.effective_from,
       d.effective_to,
       coalesce(x.nominee_count, 0) AS nominee_count,
       x.share_text
  FROM (SELECT DISTINCT ON (dd.employee_id, dd.scheme_id) dd.*
          FROM hr.nominee_declarations dd
         ORDER BY dd.employee_id, dd.scheme_id, dd.effective_from DESC, dd.created_at DESC) d
  JOIN hr.employees e       ON e.id = d.employee_id
  JOIN hr.nominee_schemes s ON s.id = d.scheme_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to)
  LEFT JOIN LATERAL (
    SELECT count(*)::int AS nominee_count,
           string_agg(CASE WHEN n.share_bps % 100 = 0 THEN (n.share_bps / 100)::text
                           ELSE (n.share_bps / 100)::text || '.' || lpad((n.share_bps % 100)::text, 2, '0')
                      END
                      || '% '
                      || CASE WHEN n.relation = 'other' THEN n.relation_other ELSE initcap(n.relation) END,
                      ', ' ORDER BY n.share_bps DESC, n.sort_order, n.name_en) AS share_text
      FROM hr.nominees n
     WHERE n.declaration_id = d.id
  ) x ON true;

-- Employees whose current status kind is active or prl and who, for an active scheme
-- with required_for_active, have no verified declaration valid today. A superseded
-- declaration counts for the days it was in force (a newer one may start later).
CREATE VIEW hr.v_missing_nominees WITH (security_invoker = true) AS
SELECT e.id          AS employee_id,
       e.employee_no,
       nm.name_en    AS employee_name_en,
       o.name_en     AS office_name_en,
       s.scheme_code,
       s.name_en     AS scheme_name_en
  FROM hr.employees e
  JOIN hr.employment_statuses st
    ON st.id = e.current_status_id AND st.status_kind IN ('active', 'prl')
  JOIN hr.nominee_schemes s ON s.is_active AND s.required_for_active
  LEFT JOIN hr.offices o ON o.id = e.current_office_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to)
 WHERE NOT EXISTS (SELECT 1 FROM hr.nominee_declarations d
                    WHERE d.employee_id = e.id AND d.scheme_id = s.id
                      AND d.status IN ('verified', 'superseded')
                      AND d.effective_from <= current_date
                      AND (d.effective_to IS NULL OR current_date < d.effective_to));

-- =====================================================================================
-- Row-level security
-- =====================================================================================

ALTER TABLE hr.nominee_schemes      ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.nominee_schemes      FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.nominee_declarations ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.nominee_declarations FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.nominees             ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.nominees             FORCE ROW LEVEL SECURITY;

CREATE POLICY owner_all ON hr.nominee_schemes      FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.nominee_declarations FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.nominees             FOR ALL TO rakub_owner USING (true) WITH CHECK (true);

-- Schemes: readable by everyone signed in; writes need edit on nominees.
CREATE POLICY nominee_schemes_select ON hr.nominee_schemes FOR SELECT TO rakub_app, rakub_report
  USING (true);
CREATE POLICY nominee_schemes_insert ON hr.nominee_schemes FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('nominees', 'edit')));
CREATE POLICY nominee_schemes_update ON hr.nominee_schemes FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('nominees', 'edit')))
  WITH CHECK ((SELECT hr.has_permission('nominees', 'edit')));

-- Declarations: HR with view who can see the employee, or the employee themself.
-- Writes: the employee, or HR (create to insert; edit or approve to update). The
-- workflow trigger decides which step each may take.
CREATE POLICY nominee_declarations_select ON hr.nominee_declarations FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('nominees', 'view')) AND hr.can_see_employee(employee_id))
         OR employee_id = (SELECT hr.current_employee_id()));
CREATE POLICY nominee_declarations_insert ON hr.nominee_declarations FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (employee_id = (SELECT hr.current_employee_id())
              OR ((SELECT hr.has_permission('nominees', 'create')) AND hr.can_see_employee(employee_id)));
CREATE POLICY nominee_declarations_update ON hr.nominee_declarations FOR UPDATE TO rakub_app, rakub_report
  USING (employee_id = (SELECT hr.current_employee_id())
         OR (((SELECT hr.has_permission('nominees', 'edit')) OR (SELECT hr.has_permission('nominees', 'approve')))
             AND hr.can_see_employee(employee_id)))
  WITH CHECK (employee_id = (SELECT hr.current_employee_id())
              OR (((SELECT hr.has_permission('nominees', 'edit')) OR (SELECT hr.has_permission('nominees', 'approve')))
                  AND hr.can_see_employee(employee_id)));

-- Nominees: readable when the declaration is readable (the subquery applies the
-- declarations policy). Writes: the employee, or HR (create to insert, edit to update).
CREATE POLICY nominees_select ON hr.nominees FOR SELECT TO rakub_app, rakub_report
  USING (EXISTS (SELECT 1 FROM hr.nominee_declarations d WHERE d.id = nominees.declaration_id));
CREATE POLICY nominees_insert ON hr.nominees FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (EXISTS (SELECT 1 FROM hr.nominee_declarations d
                       WHERE d.id = nominees.declaration_id
                         AND (d.employee_id = (SELECT hr.current_employee_id())
                              OR ((SELECT hr.has_permission('nominees', 'create'))
                                  AND hr.can_see_employee(d.employee_id)))));
CREATE POLICY nominees_update ON hr.nominees FOR UPDATE TO rakub_app, rakub_report
  USING (EXISTS (SELECT 1 FROM hr.nominee_declarations d
                  WHERE d.id = nominees.declaration_id
                    AND (d.employee_id = (SELECT hr.current_employee_id())
                         OR ((SELECT hr.has_permission('nominees', 'edit'))
                             AND hr.can_see_employee(d.employee_id)))))
  WITH CHECK (EXISTS (SELECT 1 FROM hr.nominee_declarations d
                       WHERE d.id = nominees.declaration_id
                         AND (d.employee_id = (SELECT hr.current_employee_id())
                              OR ((SELECT hr.has_permission('nominees', 'edit'))
                                  AND hr.can_see_employee(d.employee_id)))));

-- =====================================================================================
-- Grants
-- =====================================================================================

-- Default privileges gave rakub_app INSERT and UPDATE on the views too; they are read-only.
REVOKE INSERT, UPDATE ON hr.v_nominee_summary, hr.v_missing_nominees FROM rakub_app;
GRANT SELECT ON hr.v_nominee_summary, hr.v_missing_nominees TO rakub_app, rakub_report;

GRANT EXECUTE ON FUNCTION hr.current_nominees(uuid, text, date) TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.set_nominee_id(uuid, text)         TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.reveal_nominee_id(uuid)            TO rakub_app;
-- hr.supersede_nominee_declarations and the trigger functions: no grants
-- (trg_30_nominee_supersede calls the supersede function as rakub_owner).

SELECT hr.assert_rls_conventions();

COMMIT;

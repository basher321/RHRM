-- 018_provident_fund.sql  (spec 18 - Provident fund (M16, M17, M18))
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- Provident fund: the index register, contribution rates, half-yearly branch charts, an
-- append-only ledger, liens, the yearly 30 June interest run, the balancing register,
-- advances with recovery, and the final settlement paid to the employee or the nominees.
-- Parameters: db/seed/018_pf.sql.
--
-- Money is whole poisha (BIGINT), rates are basis points (INTEGER). Rounding half up for
-- a >= 0 and b > 0 is (2a + b) / (2b) in integer division; 'rounded down' is a / b and
-- 'ceil' is (a + b - 1) / b.
--
-- Half-year keys: 'YYYY-JD' = 1 Jul .. 31 Dec of YYYY, 'YYYY-JJ' = 1 Jan .. 30 Jun of
-- YYYY. Fiscal year F (July-June) is F-JD followed by (F+1)-JJ.
--
-- Effective-dated rates follow CLAUDE.md: daterange(effective_from, effective_to, '[)'),
-- so effective_to is exclusive and a rate is valid on d when
-- effective_from <= d AND (effective_to IS NULL OR d < effective_to).
--
-- Actors:
--   system - current_user = rakub_owner, i.e. inside the SECURITY DEFINER functions of
--            this migration; they check the caller's permission themselves. Business
--            rules (balances, transitions, status) apply to the system too.
-- Ledger rows of kind opening and adjustment may be added by the app (provident_fund
-- 'approve'); every other kind is written only by the system.
--
-- Concurrency: every ledger insert and every advance approval takes a transaction
-- advisory lock on the account ('pf_account:' || id), so balance checks are serialised
-- per account.
--
-- Dependency: hr.propose_pf_final_settlement and the settlement approval read
-- hr.observation_persons (step 17) at run time.
--
-- RLS recursion: policies on the account-owned tables look up hr.pf_accounts (whose
-- policy reads hr.employees through hr.can_see_employee) and call hr.has_permission
-- (SECURITY DEFINER). hr.pf_accounts never reads back into the other PF tables.

BEGIN;

-- =====================================================================================
-- Half-year helpers
-- =====================================================================================

CREATE FUNCTION hr.pf_half_key(p_date date) RETURNS text
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE
SET search_path = hr, pg_temp
AS $$
  SELECT to_char(p_date, 'YYYY') || CASE WHEN extract(month FROM p_date) >= 7 THEN '-JD' ELSE '-JJ' END
$$;

CREATE FUNCTION hr.pf_half_range(p_key text) RETURNS daterange
LANGUAGE plpgsql IMMUTABLE STRICT PARALLEL SAFE
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_year int;
BEGIN
  IF p_key !~ '^[0-9]{4}-(JD|JJ)$' THEN
    RAISE EXCEPTION 'Invalid PF half-year key ''%'' (expected YYYY-JD or YYYY-JJ)', p_key
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  v_year := left(p_key, 4)::int;
  IF right(p_key, 2) = 'JD' THEN
    RETURN daterange(make_date(v_year, 7, 1), make_date(v_year + 1, 1, 1), '[)');
  END IF;
  RETURN daterange(make_date(v_year, 1, 1), make_date(v_year, 7, 1), '[)');
END
$$;

-- =====================================================================================
-- A. Accounts and contribution rates
-- =====================================================================================

CREATE TABLE hr.pf_accounts (
  id                      uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id             uuid        NOT NULL UNIQUE REFERENCES hr.employees (id) ON DELETE RESTRICT,
  alphabet                CHAR(1)     NOT NULL CHECK (alphabet ~ '^[A-Z]$'),
  index_no                TEXT        NOT NULL UNIQUE,      -- filled by trigger when empty
  folio_no                TEXT        NULL,
  opened_on               DATE        NOT NULL,
  first_posting_office_id uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  status                  TEXT        NOT NULL DEFAULT 'active'
                            CHECK (status IN ('active', 'stopped', 'settled')),
  stopped_on              DATE        NULL,
  settled_on              DATE        NULL,
  remarks                 TEXT        NULL,
  created_at              timestamptz NOT NULL DEFAULT now(),
  updated_at              timestamptz NOT NULL DEFAULT now(),
  CHECK (status <> 'stopped' OR stopped_on IS NOT NULL),
  CHECK ((status = 'settled') = (settled_on IS NOT NULL))
);
CREATE INDEX pf_accounts_first_posting_office_id_idx ON hr.pf_accounts (first_posting_office_id);
SELECT hr.attach_standard_triggers('hr.pf_accounts');

-- Insert: starts active; index_no = alphabet || '-' || next pf_index_no when empty.
-- Update: a settled account never changes; employee_id, alphabet and index_no never
-- change; only the system (settlement approval) sets status 'settled'.
CREATE FUNCTION hr.check_pf_account() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system  boolean := current_user = 'rakub_owner';
  v_changed text[];
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'active' THEN
      RAISE EXCEPTION 'A new PF account must start as active'
        USING ERRCODE = 'check_violation';
    END IF;
    IF coalesce(btrim(NEW.index_no), '') = '' THEN
      NEW.index_no := NEW.alphabet || '-' || hr.next_number('pf_index_no');
    END IF;
    RETURN NEW;
  END IF;

  IF OLD.status = 'settled' THEN
    RAISE EXCEPTION 'PF account % is settled; it can no longer change', OLD.index_no
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
    FROM jsonb_each(to_jsonb(NEW)) AS n (key, value)
   WHERE (to_jsonb(OLD) -> n.key) IS DISTINCT FROM n.value
     AND n.key IN ('id', 'employee_id', 'alphabet', 'index_no', 'created_at');
  IF v_changed IS NOT NULL THEN
    RAISE EXCEPTION 'PF account %: % cannot be changed', OLD.index_no, array_to_string(v_changed, ', ')
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.status = 'settled' AND NOT v_system THEN
    RAISE EXCEPTION 'A PF account is settled only by approving its final settlement'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_pf_account BEFORE INSERT OR UPDATE ON hr.pf_accounts
  FOR EACH ROW EXECUTE FUNCTION hr.check_pf_account();

CREATE TABLE hr.pf_contribution_rates (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  account_id     uuid        NOT NULL REFERENCES hr.pf_accounts (id) ON DELETE RESTRICT,
  rate_bps       INTEGER     NOT NULL,
  effective_from DATE        NOT NULL,
  effective_to   DATE        NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  CHECK (effective_to IS NULL OR effective_to > effective_from),
  CONSTRAINT pf_contribution_rates_no_overlap EXCLUDE USING gist
    (account_id WITH =, daterange(effective_from, effective_to, '[)') WITH &&)
);
CREATE INDEX pf_contribution_rates_account_from_idx ON hr.pf_contribution_rates (account_id, effective_from);
SELECT hr.attach_standard_triggers('hr.pf_contribution_rates');

-- The rate must lie between pf_contribution_min_bps and pf_contribution_max_bps valid
-- on effective_from.
CREATE FUNCTION hr.check_pf_contribution_rate() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_min integer := hr.param('pf_contribution_min_bps', NEW.effective_from)::integer;
  v_max integer := hr.param('pf_contribution_max_bps', NEW.effective_from)::integer;
BEGIN
  IF NEW.rate_bps < v_min OR NEW.rate_bps > v_max THEN
    RAISE EXCEPTION 'PF contribution rate % bps is outside the allowed range % - % bps',
      NEW.rate_bps, v_min, v_max
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_pf_contribution_rate BEFORE INSERT OR UPDATE ON hr.pf_contribution_rates
  FOR EACH ROW EXECUTE FUNCTION hr.check_pf_contribution_rate();

-- =====================================================================================
-- C (part). Liens
-- =====================================================================================

CREATE TABLE hr.pf_liens (
  id            uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  account_id    uuid        NOT NULL REFERENCES hr.pf_accounts (id) ON DELETE RESTRICT,
  amount_poisha BIGINT      NOT NULL CHECK (amount_poisha > 0),
  currency_code CHAR(3)     NOT NULL DEFAULT 'BDT',
  reason        TEXT        NOT NULL,
  marked_on     DATE        NOT NULL,
  released_on   DATE        NULL,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  CHECK (released_on IS NULL OR released_on >= marked_on)
);
CREATE INDEX pf_liens_account_id_idx ON hr.pf_liens (account_id);
SELECT hr.attach_standard_triggers('hr.pf_liens');

-- =====================================================================================
-- E. Advances (M17)
-- =====================================================================================

CREATE TABLE hr.pf_advances (
  id                 uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  account_id         uuid        NOT NULL REFERENCES hr.pf_accounts (id) ON DELETE RESTRICT,
  advance_kind       TEXT        NOT NULL
                       CHECK (advance_kind IN ('refundable', 'refundable_medical_house', 'non_refundable')),
  applied_on         DATE        NOT NULL,
  purpose            TEXT        NOT NULL,
  requested_poisha   BIGINT      NOT NULL CHECK (requested_poisha > 0),
  eligible_poisha    BIGINT      NULL CHECK (eligible_poisha >= 0),
  approved_poisha    BIGINT      NULL CHECK (approved_poisha > 0),
  installments       SMALLINT    NULL CHECK (installments > 0),
  installment_poisha BIGINT      NULL CHECK (installment_poisha > 0),
  disbursed_on       DATE        NULL,
  recovered_poisha   BIGINT      NOT NULL DEFAULT 0,
  currency_code      CHAR(3)     NOT NULL DEFAULT 'BDT',
  status             TEXT        NOT NULL DEFAULT 'draft'
                       CHECK (status IN ('draft', 'approved', 'disbursed', 'closed', 'rejected', 'cancelled')),
  created_by         uuid        NOT NULL DEFAULT hr.current_user_id()
                       REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  approved_by        uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  approved_at        timestamptz NULL,
  reject_reason      TEXT        NULL,
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now(),
  -- recovered_poisha never exceeds approved_poisha.
  CHECK (recovered_poisha >= 0 AND recovered_poisha <= coalesce(approved_poisha, 0)),
  CHECK (status <> 'rejected' OR reject_reason IS NOT NULL),
  CHECK (status NOT IN ('disbursed', 'closed') OR disbursed_on IS NOT NULL)
);
CREATE INDEX pf_advances_account_id_idx  ON hr.pf_advances (account_id);
CREATE INDEX pf_advances_created_by_idx  ON hr.pf_advances (created_by);
CREATE INDEX pf_advances_approved_by_idx ON hr.pf_advances (approved_by);
SELECT hr.attach_standard_triggers('hr.pf_advances');

-- Insert: draft without approval, disbursement or recovery data; the account active.
-- Transitions: draft->approved, draft->rejected, draft->cancelled, approved->disbursed,
-- approved->cancelled, disbursed->closed (system). closed, rejected and cancelled never
-- change. In draft the maker may edit the request (and pre-fill approved_poisha /
-- installments); recovered_poisha is changed only by the system (posted charts) and
-- only while disbursed; a refundable advance whose recovery reaches approved_poisha
-- closes automatically.
CREATE FUNCTION hr.check_pf_advance() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system     boolean := current_user = 'rakub_owner';
  v_me         uuid    := hr.current_user_id();
  c_refundable constant text[] := ARRAY['refundable', 'refundable_medical_house'];
  v_allowed    text[];
  v_changed    text[];
  v_acc_status text;
  v_max_inst   integer;
  v_max_open   integer;
  v_open       integer;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'draft' OR NEW.eligible_poisha IS NOT NULL OR NEW.installment_poisha IS NOT NULL
       OR NEW.disbursed_on IS NOT NULL OR NEW.recovered_poisha <> 0
       OR NEW.approved_by IS NOT NULL OR NEW.approved_at IS NOT NULL THEN
      RAISE EXCEPTION 'A new PF advance must start as draft without approval, disbursement or recovery data'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system AND NEW.created_by IS DISTINCT FROM v_me THEN
      RAISE EXCEPTION 'created_by must be the current user'
        USING ERRCODE = 'check_violation';
    END IF;
    SELECT a.status INTO v_acc_status FROM hr.pf_accounts a WHERE a.id = NEW.account_id;
    IF v_acc_status IS DISTINCT FROM 'active' THEN
      RAISE EXCEPTION 'PF account % is not active; it cannot take an advance', NEW.account_id
        USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
  END IF;

  IF OLD.status IN ('closed', 'rejected', 'cancelled') THEN
    RAISE EXCEPTION 'PF advance % is %; it can no longer change', OLD.id, OLD.status
      USING ERRCODE = 'check_violation';
  END IF;

  -- No status change ---------------------------------------------------------------
  IF NEW.status = OLD.status THEN
    IF OLD.status = 'draft' THEN
      v_allowed := ARRAY['updated_at', 'advance_kind', 'applied_on', 'purpose', 'requested_poisha',
                         'approved_poisha', 'installments'];
    ELSE
      v_allowed := ARRAY['updated_at', 'recovered_poisha'];
    END IF;
    SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
      FROM jsonb_each(to_jsonb(NEW)) AS n (key, value)
     WHERE (to_jsonb(OLD) -> n.key) IS DISTINCT FROM n.value
       AND n.key <> ALL (v_allowed);
    IF v_changed IS NOT NULL THEN
      RAISE EXCEPTION 'PF advance % (%): % cannot be changed', OLD.id, OLD.status,
        array_to_string(v_changed, ', ')
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.recovered_poisha <> OLD.recovered_poisha THEN
      IF NOT v_system THEN
        RAISE EXCEPTION 'recovered_poisha is updated only by posted PF charts'
          USING ERRCODE = 'check_violation';
      END IF;
      IF OLD.status <> 'disbursed' OR NOT (OLD.advance_kind = ANY (c_refundable)) THEN
        RAISE EXCEPTION 'Only a disbursed refundable advance can be recovered (advance % is % %)',
          OLD.id, OLD.status, OLD.advance_kind
          USING ERRCODE = 'check_violation';
      END IF;
      IF NEW.recovered_poisha = NEW.approved_poisha THEN
        NEW.status := 'closed';               -- system: fully recovered
      END IF;
    END IF;
    RETURN NEW;
  END IF;

  -- Transitions --------------------------------------------------------------------
  IF NOT ((OLD.status = 'draft'     AND NEW.status IN ('approved', 'rejected', 'cancelled'))
       OR (OLD.status = 'approved'  AND NEW.status IN ('disbursed', 'cancelled'))
       OR (OLD.status = 'disbursed' AND NEW.status = 'closed')) THEN
    RAISE EXCEPTION 'A PF advance cannot go from % to %', OLD.status, NEW.status
      USING ERRCODE = 'check_violation';
  END IF;

  v_allowed := CASE NEW.status
                 WHEN 'approved'  THEN ARRAY['approved_poisha', 'installments', 'eligible_poisha',
                                             'installment_poisha', 'approved_by', 'approved_at']
                 WHEN 'rejected'  THEN ARRAY['reject_reason']
                 WHEN 'disbursed' THEN ARRAY['disbursed_on']
                 ELSE ARRAY[]::text[]
               END || ARRAY['updated_at', 'status'];
  SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
    FROM jsonb_each(to_jsonb(NEW)) AS n (key, value)
   WHERE (to_jsonb(OLD) -> n.key) IS DISTINCT FROM n.value
     AND n.key <> ALL (v_allowed);
  IF v_changed IS NOT NULL THEN
    RAISE EXCEPTION 'PF advance % (% -> %): % cannot be changed', OLD.id, OLD.status, NEW.status,
      array_to_string(v_changed, ', ')
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status = 'approved' THEN
    IF NOT v_system THEN
      IF NOT hr.has_permission('provident_fund', 'approve') THEN
        RAISE EXCEPTION 'Approving a PF advance needs approve on provident_fund'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF v_me IS NOT DISTINCT FROM OLD.created_by THEN
        RAISE EXCEPTION 'The creator cannot approve their own PF advance'
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    PERFORM pg_advisory_xact_lock(hashtext('pf_account:' || NEW.account_id::text));
    SELECT a.status INTO v_acc_status FROM hr.pf_accounts a WHERE a.id = NEW.account_id;
    IF v_acc_status IS DISTINCT FROM 'active' THEN
      RAISE EXCEPTION 'PF account % is not active; the advance cannot be approved', NEW.account_id
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.approved_poisha IS NULL THEN
      RAISE EXCEPTION 'Approving a PF advance needs approved_poisha'
        USING ERRCODE = 'check_violation';
    END IF;
    NEW.eligible_poisha := hr.pf_advance_eligible(NEW.account_id, NEW.advance_kind, current_date);
    IF NEW.approved_poisha > NEW.eligible_poisha THEN
      RAISE EXCEPTION 'Approved amount % poisha is above the eligible amount % poisha',
        NEW.approved_poisha, NEW.eligible_poisha
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.approved_poisha > NEW.requested_poisha THEN
      RAISE EXCEPTION 'Approved amount % poisha is above the requested amount % poisha',
        NEW.approved_poisha, NEW.requested_poisha
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.advance_kind = ANY (c_refundable) THEN
      v_max_inst := hr.param('pf_refundable_max_installments', current_date)::integer;
      IF NEW.installments IS NULL OR NEW.installments < 1 OR NEW.installments > v_max_inst THEN
        RAISE EXCEPTION 'A refundable PF advance needs installments between 1 and % (got %)',
          v_max_inst, NEW.installments
          USING ERRCODE = 'check_violation';
      END IF;
      NEW.installment_poisha := (NEW.approved_poisha + NEW.installments - 1) / NEW.installments;
      v_max_open := hr.param('pf_max_open_refundable', current_date)::integer;
      SELECT count(*) INTO v_open
        FROM hr.pf_advances x
       WHERE x.account_id = NEW.account_id
         AND x.id <> NEW.id
         AND x.advance_kind = ANY (c_refundable)
         AND x.status IN ('approved', 'disbursed');
      IF v_open >= v_max_open THEN
        RAISE EXCEPTION 'PF account % already has % open refundable advance(s); at most % allowed',
          NEW.account_id, v_open, v_max_open
          USING ERRCODE = 'check_violation';
      END IF;
    ELSE
      NEW.installments       := NULL;
      NEW.installment_poisha := NULL;
    END IF;
    NEW.approved_by := v_me;
    NEW.approved_at := now();

  ELSIF NEW.status = 'rejected' THEN
    IF NOT v_system AND NOT hr.has_permission('provident_fund', 'approve') THEN
      RAISE EXCEPTION 'Rejecting a PF advance needs approve on provident_fund'
        USING ERRCODE = 'insufficient_privilege';
    END IF;

  ELSIF NEW.status = 'cancelled' THEN
    IF NOT v_system AND NOT (hr.has_permission('provident_fund', 'create')
                             OR hr.has_permission('provident_fund', 'edit')) THEN
      RAISE EXCEPTION 'Cancelling a PF advance needs create or edit on provident_fund'
        USING ERRCODE = 'insufficient_privilege';
    END IF;

  ELSIF NEW.status = 'disbursed' THEN
    IF NOT v_system AND NOT hr.has_permission('provident_fund', 'edit') THEN
      RAISE EXCEPTION 'Disbursing a PF advance needs edit on provident_fund'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF NEW.disbursed_on IS NULL THEN
      RAISE EXCEPTION 'Disbursing a PF advance needs disbursed_on'
        USING ERRCODE = 'check_violation';
    END IF;

  ELSIF NEW.status = 'closed' THEN
    IF NOT v_system THEN
      RAISE EXCEPTION 'A PF advance is closed only by the system'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.advance_kind = ANY (c_refundable) AND NEW.recovered_poisha <> NEW.approved_poisha THEN
      RAISE EXCEPTION 'Refundable PF advance % is not fully recovered (% of %)', NEW.id,
        NEW.recovered_poisha, NEW.approved_poisha
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_pf_advance BEFORE INSERT OR UPDATE ON hr.pf_advances
  FOR EACH ROW EXECUTE FUNCTION hr.check_pf_advance();

-- On approved -> disbursed: the 'advance' debit of approved_poisha on disbursed_on; a
-- non_refundable advance then closes. SECURITY DEFINER (the debit is a system row);
-- trg_20 has checked the user.
CREATE FUNCTION hr.pf_advance_effects() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
BEGIN
  INSERT INTO hr.pf_ledger (account_id, entry_date, entry_kind, entry_side, amount_poisha,
                            advance_id, remarks)
  VALUES (NEW.account_id, NEW.disbursed_on, 'advance', 'debit', NEW.approved_poisha,
          NEW.id, 'PF advance (' || NEW.advance_kind || ')');
  IF NEW.advance_kind = 'non_refundable' THEN
    UPDATE hr.pf_advances SET status = 'closed' WHERE id = NEW.id;
  END IF;
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_pf_advance_effects AFTER UPDATE ON hr.pf_advances
  FOR EACH ROW WHEN (OLD.status = 'approved' AND NEW.status = 'disbursed')
  EXECUTE FUNCTION hr.pf_advance_effects();

-- =====================================================================================
-- B. Branch charts (half-yearly)
-- =====================================================================================

CREATE TABLE hr.pf_charts (
  id           uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  office_id    uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  half_key     TEXT        NOT NULL CHECK (half_key ~ '^[0-9]{4}-(JD|JJ)$'),
  status       TEXT        NOT NULL DEFAULT 'draft'
                 CHECK (status IN ('draft', 'submitted', 'posted', 'returned')),
  created_by   uuid        NOT NULL DEFAULT hr.current_user_id()
                 REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  submitted_at timestamptz NULL,
  posted_by    uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  posted_at    timestamptz NULL,
  return_note  TEXT        NULL,
  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now(),
  UNIQUE (office_id, half_key)                 -- also serves the office_id foreign key
);
CREATE INDEX pf_charts_created_by_idx ON hr.pf_charts (created_by);
CREATE INDEX pf_charts_posted_by_idx  ON hr.pf_charts (posted_by);
SELECT hr.attach_standard_triggers('hr.pf_charts');

-- Insert: draft without submit/post data. Transitions: draft->submitted,
-- submitted->returned (note required), returned->submitted, submitted->posted. Posting
-- needs approve on provident_fund by a user other than created_by and only after the
-- half-year has ended. A posted chart never changes. office_id, half_key and created_by
-- never change.
CREATE FUNCTION hr.check_pf_chart() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system  boolean := current_user = 'rakub_owner';
  v_me      uuid    := hr.current_user_id();
  v_allowed text[];
  v_changed text[];
  v_end     date;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'draft' OR NEW.submitted_at IS NOT NULL OR NEW.posted_by IS NOT NULL
       OR NEW.posted_at IS NOT NULL THEN
      RAISE EXCEPTION 'A new PF chart must start as draft without submit or post data'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system AND NEW.created_by IS DISTINCT FROM v_me THEN
      RAISE EXCEPTION 'created_by must be the current user'
        USING ERRCODE = 'check_violation';
    END IF;
    PERFORM hr.pf_half_range(NEW.half_key);
    RETURN NEW;
  END IF;

  IF OLD.status = 'posted' THEN
    RAISE EXCEPTION 'PF chart % % is posted; it can no longer change', OLD.office_id, OLD.half_key
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status = OLD.status THEN
    v_allowed := ARRAY['updated_at', 'return_note'];
  ELSIF (OLD.status = 'draft'     AND NEW.status = 'submitted')
     OR (OLD.status = 'returned'  AND NEW.status = 'submitted') THEN
    v_allowed := ARRAY['updated_at', 'status', 'submitted_at'];
  ELSIF OLD.status = 'submitted' AND NEW.status = 'returned' THEN
    v_allowed := ARRAY['updated_at', 'status', 'return_note'];
  ELSIF OLD.status = 'submitted' AND NEW.status = 'posted' THEN
    v_allowed := ARRAY['updated_at', 'status', 'posted_by', 'posted_at'];
  ELSE
    RAISE EXCEPTION 'A PF chart cannot go from % to %', OLD.status, NEW.status
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
    FROM jsonb_each(to_jsonb(NEW)) AS n (key, value)
   WHERE (to_jsonb(OLD) -> n.key) IS DISTINCT FROM n.value
     AND n.key <> ALL (v_allowed);
  IF v_changed IS NOT NULL THEN
    RAISE EXCEPTION 'PF chart % %: % cannot be changed', OLD.office_id, OLD.half_key,
      array_to_string(v_changed, ', ')
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status = OLD.status THEN
    RETURN NEW;
  END IF;

  IF NEW.status = 'submitted' THEN
    NEW.submitted_at := now();

  ELSIF NEW.status = 'returned' THEN
    IF coalesce(btrim(NEW.return_note), '') = '' THEN
      RAISE EXCEPTION 'Returning a PF chart needs a return_note'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system AND NOT hr.has_permission('provident_fund', 'approve') THEN
      RAISE EXCEPTION 'Returning a PF chart needs approve on provident_fund'
        USING ERRCODE = 'insufficient_privilege';
    END IF;

  ELSIF NEW.status = 'posted' THEN
    IF NOT v_system THEN
      IF NOT hr.has_permission('provident_fund', 'approve') THEN
        RAISE EXCEPTION 'Posting a PF chart needs approve on provident_fund'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF v_me IS NOT DISTINCT FROM OLD.created_by THEN
        RAISE EXCEPTION 'The creator cannot post their own PF chart'
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    v_end := upper(hr.pf_half_range(NEW.half_key)) - 1;
    IF current_date <= v_end THEN
      RAISE EXCEPTION 'PF chart for % can be posted only after the half-year ends on %', NEW.half_key, v_end
        USING ERRCODE = 'check_violation';
    END IF;
    NEW.posted_by := v_me;
    NEW.posted_at := now();
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_pf_chart BEFORE INSERT OR UPDATE ON hr.pf_charts
  FOR EACH ROW EXECUTE FUNCTION hr.check_pf_chart();

CREATE TABLE hr.pf_chart_lines (
  id                      uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  chart_id                uuid        NOT NULL REFERENCES hr.pf_charts (id) ON DELETE RESTRICT,
  account_id              uuid        NOT NULL REFERENCES hr.pf_accounts (id) ON DELETE RESTRICT,
  months                  SMALLINT    NOT NULL CHECK (months BETWEEN 1 AND 6),
  basic_poisha            BIGINT      NOT NULL CHECK (basic_poisha > 0),
  rate_bps                INTEGER     NOT NULL,
  current_poisha          BIGINT      NOT NULL CHECK (current_poisha >= 0),
  arrear_poisha           BIGINT      NOT NULL DEFAULT 0 CHECK (arrear_poisha >= 0),
  advance_recovery_poisha BIGINT      NOT NULL DEFAULT 0 CHECK (advance_recovery_poisha >= 0),
  advance_id              uuid        NULL REFERENCES hr.pf_advances (id) ON DELETE RESTRICT,
  total_poisha            BIGINT      GENERATED ALWAYS AS (current_poisha + arrear_poisha) STORED,
  grand_total_poisha      BIGINT      GENERATED ALWAYS AS
                            (current_poisha + arrear_poisha + advance_recovery_poisha) STORED,
  currency_code           CHAR(3)     NOT NULL DEFAULT 'BDT',
  created_at              timestamptz NOT NULL DEFAULT now(),
  updated_at              timestamptz NOT NULL DEFAULT now(),
  UNIQUE (chart_id, account_id),                -- also serves the chart_id foreign key
  CHECK (advance_recovery_poisha = 0 OR advance_id IS NOT NULL)
);
CREATE INDEX pf_chart_lines_account_id_idx ON hr.pf_chart_lines (account_id);
CREATE INDEX pf_chart_lines_advance_id_idx ON hr.pf_chart_lines (advance_id);
SELECT hr.attach_standard_triggers('hr.pf_chart_lines');

-- Lines change only while the chart is draft or returned; chart_id never changes.
-- rate_bps must equal the account's rate valid on the first day of the half-year.
-- No month after PRL: the first day of the last month covered
-- (half start + (months - 1) months) must be before prl_start_date.
-- Advance recovery needs advance_id of a disbursed refundable advance of the same
-- account, with enough left to recover.
CREATE FUNCTION hr.check_pf_chart_line() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  c_refundable constant text[] := ARRAY['refundable', 'refundable_medical_house'];
  v_chart      hr.pf_charts%ROWTYPE;
  v_start      date;
  v_last_month date;
  v_rate       integer;
  v_prl        date;
  v_adv        hr.pf_advances%ROWTYPE;
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.chart_id <> OLD.chart_id THEN
    RAISE EXCEPTION 'A PF chart line cannot move to another chart'
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT * INTO v_chart FROM hr.pf_charts c WHERE c.id = NEW.chart_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PF chart % does not exist or is not visible', NEW.chart_id
      USING ERRCODE = 'foreign_key_violation';
  END IF;
  IF v_chart.status NOT IN ('draft', 'returned') THEN
    RAISE EXCEPTION 'PF chart % % is %; its lines can change only while draft or returned',
      v_chart.office_id, v_chart.half_key, v_chart.status
      USING ERRCODE = 'check_violation';
  END IF;
  v_start := lower(hr.pf_half_range(v_chart.half_key));

  SELECT r.rate_bps INTO v_rate
    FROM hr.pf_contribution_rates r
   WHERE r.account_id = NEW.account_id
     AND r.effective_from <= v_start
     AND (r.effective_to IS NULL OR v_start < r.effective_to);
  IF v_rate IS NULL THEN
    RAISE EXCEPTION 'PF account % has no contribution rate valid on %', NEW.account_id, v_start
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.rate_bps <> v_rate THEN
    RAISE EXCEPTION 'Chart line rate % bps differs from the account''s rate % bps valid in %',
      NEW.rate_bps, v_rate, v_chart.half_key
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT e.prl_start_date INTO v_prl
    FROM hr.pf_accounts a JOIN hr.employees e ON e.id = a.employee_id
   WHERE a.id = NEW.account_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PF account % or its employee does not exist or is not visible', NEW.account_id
      USING ERRCODE = 'foreign_key_violation';
  END IF;
  v_last_month := (v_start + make_interval(months => NEW.months - 1))::date;
  IF v_last_month >= v_prl THEN
    RAISE EXCEPTION 'Chart line covers % month(s) from %; the month starting % is on or after the PRL start date %',
      NEW.months, v_start, v_last_month, v_prl
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.advance_recovery_poisha > 0 THEN
    SELECT * INTO v_adv FROM hr.pf_advances x WHERE x.id = NEW.advance_id;
    IF NOT FOUND OR v_adv.account_id <> NEW.account_id OR NOT (v_adv.advance_kind = ANY (c_refundable))
       OR v_adv.status <> 'disbursed' THEN
      RAISE EXCEPTION 'Advance recovery needs a disbursed refundable advance of the same PF account (advance %)',
        NEW.advance_id
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.advance_recovery_poisha > v_adv.approved_poisha - v_adv.recovered_poisha THEN
      RAISE EXCEPTION 'Advance recovery % poisha is more than the % poisha left on advance %',
        NEW.advance_recovery_poisha, v_adv.approved_poisha - v_adv.recovered_poisha, NEW.advance_id
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_pf_chart_line BEFORE INSERT OR UPDATE ON hr.pf_chart_lines
  FOR EACH ROW EXECUTE FUNCTION hr.check_pf_chart_line();

-- On submitted -> posted: ledger credits per line - 'contribution' (current),
-- 'arrear', 'advance_recovery' - dated the last day of the half-year, office_id = the
-- chart's office (zero amounts are skipped); then each recovery is added to its
-- advance's recovered_poisha (which closes the advance when fully recovered).
-- SECURITY DEFINER (system rows); trg_20 has checked the user.
CREATE FUNCTION hr.pf_chart_post_effects() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_end date := upper(hr.pf_half_range(NEW.half_key)) - 1;
BEGIN
  INSERT INTO hr.pf_ledger (account_id, entry_date, entry_kind, entry_side, amount_poisha,
                            office_id, chart_line_id, advance_id, remarks)
  SELECT l.account_id, v_end, x.kind, 'credit', x.amount, NEW.office_id, l.id,
         CASE WHEN x.kind = 'advance_recovery' THEN l.advance_id END,
         'PF chart ' || NEW.half_key
    FROM hr.pf_chart_lines l
   CROSS JOIN LATERAL (VALUES (1, 'contribution',     l.current_poisha),
                              (2, 'arrear',           l.arrear_poisha),
                              (3, 'advance_recovery', l.advance_recovery_poisha)) AS x (ord, kind, amount)
   WHERE l.chart_id = NEW.id
     AND x.amount > 0
   ORDER BY l.id, x.ord;

  UPDATE hr.pf_advances a
     SET recovered_poisha = a.recovered_poisha + s.amount
    FROM (SELECT l.advance_id, sum(l.advance_recovery_poisha) AS amount
            FROM hr.pf_chart_lines l
           WHERE l.chart_id = NEW.id AND l.advance_recovery_poisha > 0
           GROUP BY l.advance_id) s
   WHERE a.id = s.advance_id;
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_pf_chart_post_effects AFTER UPDATE ON hr.pf_charts
  FOR EACH ROW WHEN (OLD.status = 'submitted' AND NEW.status = 'posted')
  EXECUTE FUNCTION hr.pf_chart_post_effects();

-- =====================================================================================
-- D. Interest run (30 June)
-- =====================================================================================

CREATE TABLE hr.pf_interest_runs (
  id                uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  fiscal_year       SMALLINT    NOT NULL UNIQUE,
  balance_rate_bps  INTEGER     NOT NULL CHECK (balance_rate_bps >= 0),   -- copied from the
  jul_dec_rate_bps  INTEGER     NOT NULL CHECK (jul_dec_rate_bps >= 0),   -- parameters by
  jan_jun_rate_bps  INTEGER     NOT NULL CHECK (jan_jun_rate_bps >= 0),   -- trigger when NULL
  status            TEXT        NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'posted', 'cancelled')),
  created_by        uuid        NOT NULL DEFAULT hr.current_user_id()
                      REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  posted_by         uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  posted_at         timestamptz NULL,
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX pf_interest_runs_created_by_idx ON hr.pf_interest_runs (created_by);
CREATE INDEX pf_interest_runs_posted_by_idx  ON hr.pf_interest_runs (posted_by);
SELECT hr.attach_standard_triggers('hr.pf_interest_runs');

-- Insert: draft; rates copied from the parameters valid on 30 June of the fiscal year
-- when not given. Rates are editable while draft. Transitions: draft->posted (approve on
-- provident_fund, not created_by, only after 30 June of the fiscal year),
-- draft->cancelled (edit). posted and cancelled never change.
CREATE FUNCTION hr.check_pf_interest_run() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system  boolean := current_user = 'rakub_owner';
  v_me      uuid    := hr.current_user_id();
  v_june30  date;
  v_allowed text[];
  v_changed text[];
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'draft' OR NEW.posted_by IS NOT NULL OR NEW.posted_at IS NOT NULL THEN
      RAISE EXCEPTION 'A new PF interest run must start as draft without post data'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system AND NEW.created_by IS DISTINCT FROM v_me THEN
      RAISE EXCEPTION 'created_by must be the current user'
        USING ERRCODE = 'check_violation';
    END IF;
    v_june30 := make_date(NEW.fiscal_year + 1, 6, 30);
    NEW.balance_rate_bps := coalesce(NEW.balance_rate_bps, hr.param('pf_interest_balance_bps', v_june30)::integer);
    NEW.jul_dec_rate_bps := coalesce(NEW.jul_dec_rate_bps, hr.param('pf_interest_jul_dec_bps', v_june30)::integer);
    NEW.jan_jun_rate_bps := coalesce(NEW.jan_jun_rate_bps, hr.param('pf_interest_jan_jun_bps', v_june30)::integer);
    RETURN NEW;
  END IF;

  IF OLD.status IN ('posted', 'cancelled') THEN
    RAISE EXCEPTION 'PF interest run for fiscal year % is %; it can no longer change',
      hr.fiscal_year_label(OLD.fiscal_year), OLD.status
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status = OLD.status THEN
    v_allowed := ARRAY['updated_at', 'balance_rate_bps', 'jul_dec_rate_bps', 'jan_jun_rate_bps'];
  ELSIF NEW.status = 'posted' THEN
    v_allowed := ARRAY['updated_at', 'status', 'posted_by', 'posted_at'];
  ELSIF NEW.status = 'cancelled' THEN
    v_allowed := ARRAY['updated_at', 'status'];
  ELSE
    RAISE EXCEPTION 'A PF interest run cannot go from % to %', OLD.status, NEW.status
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
    FROM jsonb_each(to_jsonb(NEW)) AS n (key, value)
   WHERE (to_jsonb(OLD) -> n.key) IS DISTINCT FROM n.value
     AND n.key <> ALL (v_allowed);
  IF v_changed IS NOT NULL THEN
    RAISE EXCEPTION 'PF interest run %: % cannot be changed', hr.fiscal_year_label(OLD.fiscal_year),
      array_to_string(v_changed, ', ')
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status = 'posted' THEN
    IF NOT v_system THEN
      IF NOT hr.has_permission('provident_fund', 'approve') THEN
        RAISE EXCEPTION 'Posting a PF interest run needs approve on provident_fund'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF v_me IS NOT DISTINCT FROM OLD.created_by THEN
        RAISE EXCEPTION 'The creator cannot post their own PF interest run'
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    v_june30 := make_date(OLD.fiscal_year + 1, 6, 30);
    IF current_date <= v_june30 THEN
      RAISE EXCEPTION 'PF interest for fiscal year % can be posted only after %',
        hr.fiscal_year_label(OLD.fiscal_year), v_june30
        USING ERRCODE = 'check_violation';
    END IF;
    NEW.posted_by := v_me;
    NEW.posted_at := now();
  ELSIF NEW.status = 'cancelled' THEN
    IF NOT v_system AND NOT hr.has_permission('provident_fund', 'edit') THEN
      RAISE EXCEPTION 'Cancelling a PF interest run needs edit on provident_fund'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_pf_interest_run BEFORE INSERT OR UPDATE ON hr.pf_interest_runs
  FOR EACH ROW EXECUTE FUNCTION hr.check_pf_interest_run();

CREATE TABLE hr.pf_interest_lines (
  id                          uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  run_id                      uuid        NOT NULL REFERENCES hr.pf_interest_runs (id) ON DELETE RESTRICT,
  account_id                  uuid        NOT NULL REFERENCES hr.pf_accounts (id) ON DELETE RESTRICT,
  opening_balance_poisha      BIGINT      NOT NULL CHECK (opening_balance_poisha >= 0),
  jul_dec_subscription_poisha BIGINT      NOT NULL CHECK (jul_dec_subscription_poisha >= 0),
  jan_jun_subscription_poisha BIGINT      NOT NULL CHECK (jan_jun_subscription_poisha >= 0),
  interest_poisha             BIGINT      NOT NULL CHECK (interest_poisha >= 0),
  currency_code               CHAR(3)     NOT NULL DEFAULT 'BDT',
  created_at                  timestamptz NOT NULL DEFAULT now(),
  updated_at                  timestamptz NOT NULL DEFAULT now(),
  UNIQUE (run_id, account_id)                   -- also serves the run_id foreign key
);
CREATE INDEX pf_interest_lines_account_id_idx ON hr.pf_interest_lines (account_id);
SELECT hr.attach_standard_triggers('hr.pf_interest_lines');

-- Interest lines are written only by hr.calculate_pf_interest, and only while the run is
-- draft.
CREATE FUNCTION hr.check_pf_interest_line() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_status text;
BEGIN
  IF current_user <> 'rakub_owner' THEN
    RAISE EXCEPTION 'PF interest lines are written only by hr.calculate_pf_interest'
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT r.status INTO v_status FROM hr.pf_interest_runs r WHERE r.id = NEW.run_id;
  IF v_status IS DISTINCT FROM 'draft' THEN
    RAISE EXCEPTION 'PF interest run % is %; its lines can no longer change', NEW.run_id, v_status
      USING ERRCODE = 'check_violation';
  END IF;
  IF TG_OP = 'UPDATE' AND (NEW.run_id <> OLD.run_id OR NEW.account_id <> OLD.account_id) THEN
    RAISE EXCEPTION 'A PF interest line cannot move to another run or account'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_pf_interest_line BEFORE INSERT OR UPDATE ON hr.pf_interest_lines
  FOR EACH ROW EXECUTE FUNCTION hr.check_pf_interest_line();

-- On draft -> posted: one 'interest' credit per line with interest above 0, dated 30 June
-- of the fiscal year. SECURITY DEFINER (system rows); trg_20 has checked the user.
CREATE FUNCTION hr.pf_interest_post_effects() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
BEGIN
  INSERT INTO hr.pf_ledger (account_id, entry_date, entry_kind, entry_side, amount_poisha,
                            interest_line_id, remarks)
  SELECT l.account_id, make_date(NEW.fiscal_year + 1, 6, 30), 'interest', 'credit', l.interest_poisha,
         l.id, 'PF interest FY ' || hr.fiscal_year_label(NEW.fiscal_year)
    FROM hr.pf_interest_lines l
   WHERE l.run_id = NEW.id
     AND l.interest_poisha > 0
   ORDER BY l.account_id;
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_pf_interest_post_effects AFTER UPDATE ON hr.pf_interest_runs
  FOR EACH ROW WHEN (OLD.status = 'draft' AND NEW.status = 'posted')
  EXECUTE FUNCTION hr.pf_interest_post_effects();

-- =====================================================================================
-- F. Final settlement (M18)
-- =====================================================================================

CREATE TABLE hr.pf_final_settlements (
  id                         uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  account_id                 uuid        NOT NULL UNIQUE REFERENCES hr.pf_accounts (id) ON DELETE RESTRICT,
  reason                     TEXT        NOT NULL
                               CHECK (reason IN ('retirement', 'resignation', 'death', 'dismissal', 'other')),
  settlement_date            DATE        NOT NULL,
  balance_poisha             BIGINT      NOT NULL CHECK (balance_poisha >= 0),
  interest_to_date_poisha    BIGINT      NOT NULL CHECK (interest_to_date_poisha >= 0),
  outstanding_advance_poisha BIGINT      NOT NULL CHECK (outstanding_advance_poisha >= 0),
  liability_poisha           BIGINT      NOT NULL DEFAULT 0 CHECK (liability_poisha >= 0),
  net_payable_poisha         BIGINT      NOT NULL CHECK (net_payable_poisha >= 0),
  currency_code              CHAR(3)     NOT NULL DEFAULT 'BDT',
  payee_kind                 TEXT        NOT NULL CHECK (payee_kind IN ('employee', 'nominees')),
  grant_letter_document_id   uuid        NULL REFERENCES hr.documents (id) ON DELETE RESTRICT,
  status                     TEXT        NOT NULL DEFAULT 'draft'
                               CHECK (status IN ('draft', 'approved', 'paid', 'cancelled')),
  created_by                 uuid        NOT NULL DEFAULT hr.current_user_id()
                               REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  approved_by                uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  approved_at                timestamptz NULL,
  paid_on                    DATE        NULL,
  payment_ref                TEXT        NULL,
  created_at                 timestamptz NOT NULL DEFAULT now(),
  updated_at                 timestamptz NOT NULL DEFAULT now(),
  CHECK (status <> 'paid' OR (paid_on IS NOT NULL AND payment_ref IS NOT NULL))
);
CREATE INDEX pf_final_settlements_grant_letter_idx ON hr.pf_final_settlements (grant_letter_document_id);
CREATE INDEX pf_final_settlements_created_by_idx   ON hr.pf_final_settlements (created_by);
CREATE INDEX pf_final_settlements_approved_by_idx  ON hr.pf_final_settlements (approved_by);
SELECT hr.attach_standard_triggers('hr.pf_final_settlements');

-- Insert only by hr.propose_pf_final_settlement (the system), as draft.
-- Transitions: draft->approved (approve on provident_fund, not created_by),
-- draft->cancelled (create or edit), approved->paid (edit; paid_on and payment_ref).
-- paid and cancelled never change. While draft, the app may set only the grant letter;
-- the system may refresh the figures (a repeated proposal). While approved, the app may
-- set the grant letter.
CREATE FUNCTION hr.check_pf_final_settlement() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system  boolean := current_user = 'rakub_owner';
  v_me      uuid    := hr.current_user_id();
  v_allowed text[];
  v_changed text[];
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NOT v_system THEN
      RAISE EXCEPTION 'A PF final settlement is created only by hr.propose_pf_final_settlement'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.status <> 'draft' THEN
      RAISE EXCEPTION 'A new PF final settlement must start as draft'
        USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
  END IF;

  IF OLD.status IN ('paid', 'cancelled') THEN
    RAISE EXCEPTION 'PF final settlement % is %; it can no longer change', OLD.id, OLD.status
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status = OLD.status THEN
    IF OLD.status = 'draft' AND v_system THEN
      v_allowed := ARRAY['updated_at', 'grant_letter_document_id', 'reason', 'settlement_date',
                         'balance_poisha', 'interest_to_date_poisha', 'outstanding_advance_poisha',
                         'liability_poisha', 'net_payable_poisha', 'payee_kind'];
    ELSE
      v_allowed := ARRAY['updated_at', 'grant_letter_document_id'];
    END IF;
  ELSIF OLD.status = 'draft' AND NEW.status = 'approved' THEN
    v_allowed := ARRAY['updated_at', 'status', 'grant_letter_document_id', 'approved_by', 'approved_at'];
  ELSIF OLD.status = 'draft' AND NEW.status = 'cancelled' THEN
    v_allowed := ARRAY['updated_at', 'status'];
  ELSIF OLD.status = 'approved' AND NEW.status = 'paid' THEN
    v_allowed := ARRAY['updated_at', 'status', 'grant_letter_document_id', 'paid_on', 'payment_ref'];
  ELSE
    RAISE EXCEPTION 'A PF final settlement cannot go from % to %', OLD.status, NEW.status
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
    FROM jsonb_each(to_jsonb(NEW)) AS n (key, value)
   WHERE (to_jsonb(OLD) -> n.key) IS DISTINCT FROM n.value
     AND n.key <> ALL (v_allowed);
  IF v_changed IS NOT NULL THEN
    RAISE EXCEPTION 'PF final settlement % (%): % cannot be changed', OLD.id, OLD.status,
      array_to_string(v_changed, ', ')
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status = OLD.status THEN
    RETURN NEW;
  END IF;

  IF NEW.status = 'approved' THEN
    IF NOT v_system THEN
      IF NOT hr.has_permission('provident_fund', 'approve') THEN
        RAISE EXCEPTION 'Approving a PF final settlement needs approve on provident_fund'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF v_me IS NOT DISTINCT FROM OLD.created_by THEN
        RAISE EXCEPTION 'The creator cannot approve their own PF final settlement'
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    NEW.approved_by := v_me;
    NEW.approved_at := now();
  ELSIF NEW.status = 'cancelled' THEN
    IF NOT v_system AND NOT (hr.has_permission('provident_fund', 'create')
                             OR hr.has_permission('provident_fund', 'edit')) THEN
      RAISE EXCEPTION 'Cancelling a PF final settlement needs create or edit on provident_fund'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  ELSIF NEW.status = 'paid' THEN
    IF NOT v_system AND NOT hr.has_permission('provident_fund', 'edit') THEN
      RAISE EXCEPTION 'Marking a PF final settlement paid needs edit on provident_fund'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF NEW.paid_on IS NULL OR coalesce(btrim(NEW.payment_ref), '') = '' THEN
      RAISE EXCEPTION 'A paid PF final settlement needs paid_on and payment_ref'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_pf_final_settlement BEFORE INSERT OR UPDATE ON hr.pf_final_settlements
  FOR EACH ROW EXECUTE FUNCTION hr.check_pf_final_settlement();

CREATE TABLE hr.pf_settlement_payees (
  id            uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  settlement_id uuid        NOT NULL REFERENCES hr.pf_final_settlements (id) ON DELETE RESTRICT,
  nominee_id    uuid        NULL REFERENCES hr.nominees (id) ON DELETE RESTRICT,
  payee_name    TEXT        NOT NULL,
  share_bps     INTEGER     NOT NULL CHECK (share_bps > 0 AND share_bps <= 10000),
  amount_poisha BIGINT      NOT NULL CHECK (amount_poisha >= 0),
  currency_code CHAR(3)     NOT NULL DEFAULT 'BDT',
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX pf_settlement_payees_settlement_id_idx ON hr.pf_settlement_payees (settlement_id);
CREATE INDEX pf_settlement_payees_nominee_id_idx    ON hr.pf_settlement_payees (nominee_id);
SELECT hr.attach_standard_triggers('hr.pf_settlement_payees');

-- Payees are written only by hr.propose_pf_final_settlement, while the settlement is draft.
CREATE FUNCTION hr.check_pf_settlement_payee() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_status text;
BEGIN
  IF current_user <> 'rakub_owner' THEN
    RAISE EXCEPTION 'PF settlement payees are written only by hr.propose_pf_final_settlement'
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT s.status INTO v_status FROM hr.pf_final_settlements s WHERE s.id = NEW.settlement_id;
  IF v_status IS DISTINCT FROM 'draft' THEN
    RAISE EXCEPTION 'PF final settlement % is %; its payees can no longer change', NEW.settlement_id, v_status
      USING ERRCODE = 'check_violation';
  END IF;
  IF TG_OP = 'UPDATE' AND NEW.settlement_id <> OLD.settlement_id THEN
    RAISE EXCEPTION 'A PF settlement payee cannot move to another settlement'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_pf_settlement_payee BEFORE INSERT OR UPDATE ON hr.pf_settlement_payees
  FOR EACH ROW EXECUTE FUNCTION hr.check_pf_settlement_payee();

-- =====================================================================================
-- C. Ledger
-- =====================================================================================

CREATE TABLE hr.pf_ledger (
  id               uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  account_id       uuid        NOT NULL REFERENCES hr.pf_accounts (id) ON DELETE RESTRICT,
  entry_date       DATE        NOT NULL,
  half_key         TEXT        NOT NULL,          -- filled from entry_date by trigger
  entry_kind       TEXT        NOT NULL
                     CHECK (entry_kind IN ('opening', 'contribution', 'arrear', 'interest', 'advance',
                                           'advance_recovery', 'final_interest', 'final_payment',
                                           'adjustment', 'reversal')),
  entry_side       TEXT        NOT NULL CHECK (entry_side IN ('credit', 'debit')),
  amount_poisha    BIGINT      NOT NULL CHECK (amount_poisha > 0),
  currency_code    CHAR(3)     NOT NULL DEFAULT 'BDT',
  office_id        uuid        NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  chart_line_id    uuid        NULL REFERENCES hr.pf_chart_lines (id) ON DELETE RESTRICT,
  advance_id       uuid        NULL REFERENCES hr.pf_advances (id) ON DELETE RESTRICT,
  interest_line_id uuid        NULL REFERENCES hr.pf_interest_lines (id) ON DELETE RESTRICT,
  settlement_id    uuid        NULL REFERENCES hr.pf_final_settlements (id) ON DELETE RESTRICT,
  remarks          TEXT        NULL,
  created_by       uuid        NOT NULL DEFAULT hr.current_user_id()
                     REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  created_at       timestamptz NOT NULL DEFAULT now(),
  -- Each kind has a fixed side, except adjustment.
  CHECK ((entry_kind IN ('opening', 'contribution', 'arrear', 'interest', 'advance_recovery', 'final_interest')
          AND entry_side = 'credit')
      OR (entry_kind IN ('advance', 'final_payment', 'reversal') AND entry_side = 'debit')
      OR entry_kind = 'adjustment')
);
-- Also serves the account_id foreign key; used by every balance.
CREATE INDEX pf_ledger_account_date_idx       ON hr.pf_ledger (account_id, entry_date);
CREATE INDEX pf_ledger_half_kind_idx          ON hr.pf_ledger (half_key, entry_kind);
CREATE INDEX pf_ledger_office_half_idx        ON hr.pf_ledger (office_id, half_key);
CREATE INDEX pf_ledger_chart_line_id_idx      ON hr.pf_ledger (chart_line_id);
CREATE INDEX pf_ledger_advance_id_idx         ON hr.pf_ledger (advance_id);
CREATE INDEX pf_ledger_interest_line_id_idx   ON hr.pf_ledger (interest_line_id);
CREATE INDEX pf_ledger_settlement_id_idx      ON hr.pf_ledger (settlement_id);
CREATE INDEX pf_ledger_created_by_idx         ON hr.pf_ledger (created_by);
SELECT hr.attach_standard_triggers('hr.pf_ledger');

-- UPDATE is always rejected. Insert: half_key follows entry_date; a settled account
-- accepts no entry; opening and adjustment need approve on provident_fund and remarks
-- (created_by = the current user); every other kind is written only by the system. A
-- debit may never make the balance negative on its date or on any later date.
CREATE FUNCTION hr.check_pf_ledger() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system boolean := current_user = 'rakub_owner';
  v_status text;
  v_min    bigint;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    RAISE EXCEPTION 'The PF ledger is append-only; add an adjustment or reversal row instead'
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.half_key IS NULL THEN
    NEW.half_key := hr.pf_half_key(NEW.entry_date);
  ELSIF NEW.half_key <> hr.pf_half_key(NEW.entry_date) THEN
    RAISE EXCEPTION 'half_key % does not match entry_date % (expected %)', NEW.half_key, NEW.entry_date,
      hr.pf_half_key(NEW.entry_date)
      USING ERRCODE = 'check_violation';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('pf_account:' || NEW.account_id::text));
  SELECT a.status INTO v_status FROM hr.pf_accounts a WHERE a.id = NEW.account_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PF account % does not exist or is not visible', NEW.account_id
      USING ERRCODE = 'foreign_key_violation';
  END IF;
  IF v_status = 'settled' THEN
    RAISE EXCEPTION 'PF account % is settled; it accepts no further entries', NEW.account_id
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.entry_kind IN ('opening', 'adjustment') THEN
    IF coalesce(btrim(NEW.remarks), '') = '' THEN
      RAISE EXCEPTION 'An % PF ledger row needs remarks', NEW.entry_kind
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system THEN
      IF NEW.created_by IS DISTINCT FROM hr.current_user_id() THEN
        RAISE EXCEPTION 'created_by must be the current user'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NOT hr.has_permission('provident_fund', 'approve') THEN
        RAISE EXCEPTION 'An % PF ledger row needs approve on provident_fund', NEW.entry_kind
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
  ELSIF NOT v_system THEN
    RAISE EXCEPTION 'PF ledger rows of kind % are written only by the provident fund functions', NEW.entry_kind
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.entry_side = 'debit' THEN
    -- Lowest balance from entry_date onwards: the balance on entry_date and the running
    -- balance at the end of every later date.
    SELECT least(hr.pf_balance(NEW.account_id, NEW.entry_date),
                 (SELECT min(x.running)
                    FROM (SELECT l.entry_date,
                                 sum(CASE l.entry_side WHEN 'credit' THEN l.amount_poisha ELSE -l.amount_poisha END)
                                   OVER (ORDER BY l.entry_date) AS running
                            FROM hr.pf_ledger l
                           WHERE l.account_id = NEW.account_id) x
                   WHERE x.entry_date > NEW.entry_date))
      INTO v_min;
    IF v_min - NEW.amount_poisha < 0 THEN
      RAISE EXCEPTION 'A debit of % poisha on % would make the balance of PF account % negative (lowest balance from that date is % poisha)',
        NEW.amount_poisha, NEW.entry_date, NEW.account_id, v_min
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_pf_ledger BEFORE INSERT OR UPDATE ON hr.pf_ledger
  FOR EACH ROW EXECUTE FUNCTION hr.check_pf_ledger();

-- =====================================================================================
-- Balance functions (RLS applies: SECURITY INVOKER)
-- =====================================================================================

-- Credits minus debits with entry_date <= p_as_of.
CREATE FUNCTION hr.pf_balance(p_account_id uuid, p_as_of date DEFAULT current_date) RETURNS bigint
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  SELECT coalesce(sum(CASE l.entry_side WHEN 'credit' THEN l.amount_poisha ELSE -l.amount_poisha END), 0)::bigint
    FROM hr.pf_ledger l
   WHERE l.account_id = p_account_id
     AND l.entry_date <= p_as_of
$$;

-- Balance minus liens unreleased on p_as_of (marked on or before it, not released by
-- it); never below 0.
CREATE FUNCTION hr.pf_available(p_account_id uuid, p_as_of date) RETURNS bigint
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  SELECT greatest(0, hr.pf_balance(p_account_id, p_as_of)
                     - coalesce((SELECT sum(n.amount_poisha)
                                   FROM hr.pf_liens n
                                  WHERE n.account_id = p_account_id
                                    AND n.marked_on <= p_as_of
                                    AND (n.released_on IS NULL OR n.released_on > p_as_of)), 0))::bigint
$$;

-- refundable: least(3 x basic from hr.pay_on, 50% of available);
-- refundable_medical_house and non_refundable: 80% of available. Percentages are
-- rounded half up to whole poisha.
CREATE FUNCTION hr.pf_advance_eligible(p_account_id uuid, p_kind text, p_as_of date) RETURNS bigint
LANGUAGE plpgsql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_employee uuid;
  v_avail    bigint;
  v_basic    bigint;
BEGIN
  SELECT a.employee_id INTO v_employee FROM hr.pf_accounts a WHERE a.id = p_account_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PF account % does not exist or is not visible', p_account_id
      USING ERRCODE = 'no_data_found';
  END IF;
  v_avail := hr.pf_available(p_account_id, p_as_of);

  IF p_kind = 'refundable' THEN
    v_basic := (hr.pay_on(v_employee, p_as_of)).basic_poisha;
    IF v_basic IS NULL THEN
      RAISE EXCEPTION 'The employee has no issued pay fixation valid on %', p_as_of
        USING ERRCODE = 'check_violation';
    END IF;
    RETURN least(3 * v_basic, (2 * v_avail * 5000 + 10000) / 20000);
  ELSIF p_kind IN ('refundable_medical_house', 'non_refundable') THEN
    RETURN (2 * v_avail * 8000 + 10000) / 20000;
  END IF;
  RAISE EXCEPTION 'Unknown PF advance kind ''%''', p_kind
    USING ERRCODE = 'invalid_parameter_value';
END
$$;

-- =====================================================================================
-- D (function). Interest calculation
-- =====================================================================================

-- For every account active or stopped at any time in fiscal year F (opened on or before
-- 30 June F+1 and not settled before 1 July F):
--   opening  = balance on 30 June F (after that year's interest),
--   jul_dec  = contribution + arrear credits of half F-JD,
--   jan_jun  = contribution + arrear credits of half (F+1)-JJ,
--   interest = round_half_up((opening x balance_rate + jul_dec x jul_dec_rate
--                             + jan_jun x jan_jun_rate) / 10000).
-- Replaces the lines of the draft run: lines are upserted per account, and lines of
-- accounts that no longer qualify are set to 0 (rows are never deleted; posting skips
-- zero interest). Needs edit on provident_fund. Returns the number of qualifying
-- accounts. SECURITY DEFINER: checks the permission first.
CREATE FUNCTION hr.calculate_pf_interest(p_run_id uuid) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_run      hr.pf_interest_runs%ROWTYPE;
  v_open_day date;
  v_start    date;
  v_end      date;
  v_jd       text;
  v_jj       text;
  v_count    integer;
BEGIN
  IF NOT hr.has_permission('provident_fund', 'edit') THEN
    RAISE EXCEPTION 'Calculating PF interest needs edit on provident_fund'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO v_run FROM hr.pf_interest_runs r WHERE r.id = p_run_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PF interest run % does not exist', p_run_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF v_run.status <> 'draft' THEN
    RAISE EXCEPTION 'PF interest run for fiscal year % is %; only a draft run can be calculated',
      hr.fiscal_year_label(v_run.fiscal_year), v_run.status
      USING ERRCODE = 'check_violation';
  END IF;

  v_open_day := make_date(v_run.fiscal_year, 6, 30);
  v_start    := make_date(v_run.fiscal_year, 7, 1);
  v_end      := make_date(v_run.fiscal_year + 1, 6, 30);
  v_jd       := v_run.fiscal_year::text || '-JD';
  v_jj       := (v_run.fiscal_year + 1)::text || '-JJ';

  WITH acc AS (
    SELECT a.id
      FROM hr.pf_accounts a
     WHERE a.opened_on <= v_end
       AND (a.settled_on IS NULL OR a.settled_on >= v_start)
  ), led AS (
    SELECT l.account_id,
           sum(CASE WHEN l.entry_date <= v_open_day
                    THEN CASE l.entry_side WHEN 'credit' THEN l.amount_poisha ELSE -l.amount_poisha END
                    ELSE 0 END)::bigint AS opening,
           sum(CASE WHEN l.half_key = v_jd AND l.entry_kind IN ('contribution', 'arrear')
                    THEN l.amount_poisha ELSE 0 END)::bigint AS jul_dec,
           sum(CASE WHEN l.half_key = v_jj AND l.entry_kind IN ('contribution', 'arrear')
                    THEN l.amount_poisha ELSE 0 END)::bigint AS jan_jun
      FROM hr.pf_ledger l
      JOIN acc ON acc.id = l.account_id
     WHERE l.entry_date <= v_end
     GROUP BY l.account_id
  ), calc AS (
    SELECT acc.id AS account_id,
           coalesce(led.opening, 0) AS opening,
           coalesce(led.jul_dec, 0) AS jul_dec,
           coalesce(led.jan_jun, 0) AS jan_jun
      FROM acc LEFT JOIN led ON led.account_id = acc.id
  )
  INSERT INTO hr.pf_interest_lines (run_id, account_id, opening_balance_poisha, jul_dec_subscription_poisha,
                                    jan_jun_subscription_poisha, interest_poisha)
  SELECT p_run_id, c.account_id, c.opening, c.jul_dec, c.jan_jun,
         (2 * (c.opening * v_run.balance_rate_bps
               + c.jul_dec * v_run.jul_dec_rate_bps
               + c.jan_jun * v_run.jan_jun_rate_bps) + 10000) / 20000
    FROM calc c
  ON CONFLICT (run_id, account_id) DO UPDATE
     SET opening_balance_poisha      = EXCLUDED.opening_balance_poisha,
         jul_dec_subscription_poisha = EXCLUDED.jul_dec_subscription_poisha,
         jan_jun_subscription_poisha = EXCLUDED.jan_jun_subscription_poisha,
         interest_poisha             = EXCLUDED.interest_poisha;
  GET DIAGNOSTICS v_count = ROW_COUNT;

  UPDATE hr.pf_interest_lines l
     SET opening_balance_poisha = 0, jul_dec_subscription_poisha = 0,
         jan_jun_subscription_poisha = 0, interest_poisha = 0
   WHERE l.run_id = p_run_id
     AND l.account_id NOT IN (SELECT a.id
                                FROM hr.pf_accounts a
                               WHERE a.opened_on <= v_end
                                 AND (a.settled_on IS NULL OR a.settled_on >= v_start))
     AND l.interest_poisha <> 0;
  RETURN v_count;
END
$$;

-- =====================================================================================
-- F (function). Final settlement proposal
-- =====================================================================================

-- The employee must have an issued separation dated on or before p_settlement_date;
-- reason follows its kind (retired/self_retired -> retirement, resigned -> resignation,
-- deceased -> death, dismissed/removed -> dismissal, others -> other).
--   balance            = hr.pf_balance on the date;
--   interest_to_date   = round_half_up(balance x pf_interest_balance_bps x days since the
--                        last 30 June / (10000 x 365));
--   outstanding_advance = approved - recovered of open (approved or disbursed)
--                        refundable advances;
--   liability          = outstanding liabilities (amount - recovered) of the employee
--                        in hr.observation_persons;
--   net                = max(0, balance + interest - advance - liability).
-- Payees: reason 'death' -> one per nominee of hr.current_nominees(employee, 'pf', date)
-- with its share, amount = net x share / 10000 rounded down, the remainder added to the
-- first payee (sort_order, then id), error when there is none; otherwise the employee
-- with share 10000.
-- One settlement per account: if a draft already exists it is refreshed with the new
-- figures (its payees must be the same people). Needs create on provident_fund and the
-- employee's office in scope. SECURITY DEFINER: checks the permission first.
CREATE FUNCTION hr.propose_pf_final_settlement(p_account_id uuid, p_settlement_date date) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  c_refundable constant text[] := ARRAY['refundable', 'refundable_medical_house'];
  v_acc       hr.pf_accounts%ROWTYPE;
  v_office    uuid;
  v_sep_kind  text;
  v_reason    text;
  v_balance   bigint;
  v_last_jun  date;
  v_interest  bigint;
  v_advance   bigint;
  v_liability bigint;
  v_net       bigint;
  v_kind      text;
  v_noms      uuid[];
  v_names     text[];
  v_shares    integer[];
  v_amounts   bigint[];
  v_old       hr.pf_final_settlements%ROWTYPE;
  v_old_keys  text[];
  v_new_keys  text[];
  v_id        uuid;
  i           integer;
BEGIN
  IF NOT hr.has_permission('provident_fund', 'create') THEN
    RAISE EXCEPTION 'Proposing a PF final settlement needs create on provident_fund'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_settlement_date IS NULL THEN
    RAISE EXCEPTION 'propose_pf_final_settlement: the settlement date is required'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  SELECT * INTO v_acc FROM hr.pf_accounts a WHERE a.id = p_account_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PF account % does not exist', p_account_id
      USING ERRCODE = 'no_data_found';
  END IF;
  SELECT COALESCE(e.current_office_id, e.appointed_office_id) INTO v_office
    FROM hr.employees e WHERE e.id = v_acc.employee_id;
  IF NOT hr.can_see_office(v_office) THEN
    RAISE EXCEPTION 'Proposing a PF final settlement needs the employee''s office in your scope'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_acc.status = 'settled' THEN
    RAISE EXCEPTION 'PF account % is already settled', v_acc.index_no
      USING ERRCODE = 'check_violation';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('pf_account:' || p_account_id::text));

  SELECT s.separation_kind INTO v_sep_kind
    FROM hr.separations s
   WHERE s.employee_id = v_acc.employee_id
     AND s.status = 'issued'
     AND s.effective_date <= p_settlement_date
   ORDER BY s.effective_date DESC
   LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The employee of PF account % has no issued separation on or before %; a final settlement needs a separated employee',
      v_acc.index_no, p_settlement_date
      USING ERRCODE = 'check_violation';
  END IF;
  v_reason := CASE v_sep_kind
                WHEN 'retired'      THEN 'retirement'
                WHEN 'self_retired' THEN 'retirement'
                WHEN 'resigned'     THEN 'resignation'
                WHEN 'deceased'     THEN 'death'
                WHEN 'dismissed'    THEN 'dismissal'
                WHEN 'removed'      THEN 'dismissal'
                ELSE 'other'
              END;

  -- Figures --------------------------------------------------------------------------
  v_balance  := hr.pf_balance(p_account_id, p_settlement_date);
  v_last_jun := make_date(extract(year FROM p_settlement_date)::int, 6, 30);
  IF v_last_jun > p_settlement_date THEN
    v_last_jun := make_date(extract(year FROM p_settlement_date)::int - 1, 6, 30);
  END IF;
  v_interest := (2 * v_balance * hr.param('pf_interest_balance_bps', p_settlement_date)::bigint
                   * (p_settlement_date - v_last_jun) + 10000 * 365) / (2 * 10000 * 365);
  SELECT coalesce(sum(x.approved_poisha - x.recovered_poisha), 0)::bigint INTO v_advance
    FROM hr.pf_advances x
   WHERE x.account_id = p_account_id
     AND x.advance_kind = ANY (c_refundable)
     AND x.status IN ('approved', 'disbursed');
  SELECT coalesce(sum(o.liability_amount_poisha - o.liability_recovered_poisha), 0)::bigint INTO v_liability
    FROM hr.observation_persons o
   WHERE o.employee_id = v_acc.employee_id
     AND o.liability_amount_poisha IS NOT NULL;
  v_net := greatest(0, v_balance + v_interest - v_advance - v_liability);

  -- Payees ---------------------------------------------------------------------------
  IF v_reason = 'death' THEN
    v_kind := 'nominees';
    SELECT array_agg(n.id ORDER BY n.sort_order, n.id),
           array_agg(n.name_en ORDER BY n.sort_order, n.id),
           array_agg(n.share_bps ORDER BY n.sort_order, n.id)
      INTO v_noms, v_names, v_shares
      FROM hr.current_nominees(v_acc.employee_id, 'pf', p_settlement_date) n;
    IF v_noms IS NULL THEN
      RAISE EXCEPTION 'The deceased employee of PF account % has no verified PF nominee on %',
        v_acc.index_no, p_settlement_date
        USING ERRCODE = 'check_violation';
    END IF;
    v_amounts := ARRAY[]::bigint[];
    FOR i IN 1 .. cardinality(v_noms) LOOP
      v_amounts := v_amounts || (v_net * v_shares[i] / 10000);
    END LOOP;
    v_amounts[1] := v_amounts[1] + (v_net - (SELECT sum(a) FROM unnest(v_amounts) AS a)::bigint);
  ELSE
    v_kind    := 'employee';
    v_noms    := ARRAY[NULL::uuid];
    v_names   := ARRAY[(hr.employee_name_on(v_acc.employee_id, p_settlement_date)).name_en];
    v_shares  := ARRAY[10000];
    v_amounts := ARRAY[v_net];
    IF v_names[1] IS NULL THEN
      RAISE EXCEPTION 'The employee of PF account % has no name valid on %', v_acc.index_no, p_settlement_date
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  -- Insert, or refresh an existing draft ---------------------------------------------
  SELECT * INTO v_old FROM hr.pf_final_settlements s WHERE s.account_id = p_account_id;
  IF NOT FOUND THEN
    INSERT INTO hr.pf_final_settlements (account_id, reason, settlement_date, balance_poisha,
                                         interest_to_date_poisha, outstanding_advance_poisha,
                                         liability_poisha, net_payable_poisha, payee_kind)
    VALUES (p_account_id, v_reason, p_settlement_date, v_balance, v_interest, v_advance,
            v_liability, v_net, v_kind)
    RETURNING id INTO v_id;
    FOR i IN 1 .. cardinality(v_names) LOOP
      INSERT INTO hr.pf_settlement_payees (settlement_id, nominee_id, payee_name, share_bps, amount_poisha)
      VALUES (v_id, v_noms[i], v_names[i], v_shares[i], v_amounts[i]);
    END LOOP;
    RETURN v_id;
  END IF;

  IF v_old.status <> 'draft' THEN
    RAISE EXCEPTION 'PF account % already has a final settlement in status %', v_acc.index_no, v_old.status
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT array_agg(x.k ORDER BY x.k) INTO v_old_keys
    FROM (SELECT coalesce(p.nominee_id::text, 'employee') || ':' || p.share_bps AS k
            FROM hr.pf_settlement_payees p WHERE p.settlement_id = v_old.id) x;
  SELECT array_agg(x.k ORDER BY x.k) INTO v_new_keys
    FROM (SELECT coalesce(u.nom::text, 'employee') || ':' || u.share AS k
            FROM unnest(v_noms, v_shares) AS u (nom, share)) x;
  IF v_old_keys IS DISTINCT FROM v_new_keys THEN
    RAISE EXCEPTION 'The payees of the draft PF final settlement % would change; it cannot be refreshed', v_old.id
      USING ERRCODE = 'check_violation';
  END IF;
  UPDATE hr.pf_final_settlements
     SET reason = v_reason, settlement_date = p_settlement_date, balance_poisha = v_balance,
         interest_to_date_poisha = v_interest, outstanding_advance_poisha = v_advance,
         liability_poisha = v_liability, net_payable_poisha = v_net, payee_kind = v_kind
   WHERE id = v_old.id;
  FOR i IN 1 .. cardinality(v_names) LOOP
    UPDATE hr.pf_settlement_payees p
       SET amount_poisha = v_amounts[i], payee_name = v_names[i]
     WHERE p.settlement_id = v_old.id
       AND p.nominee_id IS NOT DISTINCT FROM v_noms[i];
  END LOOP;
  RETURN v_old.id;
END
$$;

-- On draft -> approved: the proposal's balance, advance and liability must still hold
-- (otherwise the draft must be refreshed with hr.propose_pf_final_settlement); then
--   'final_interest' credit of interest_to_date,
--   'reversal' debit of least(advance + liability, balance + interest),
--   'final_payment' debit of net,
-- all dated settlement_date (zero amounts skipped), so the balance ends at exactly 0;
-- the account becomes 'settled'. SECURITY DEFINER (system rows); trg_20 has checked
-- the user.
CREATE FUNCTION hr.pf_settlement_approve_effects() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  c_refundable constant text[] := ARRAY['refundable', 'refundable_medical_house'];
  v_employee  uuid;
  v_balance   bigint;
  v_total     bigint;
  v_advance   bigint;
  v_liability bigint;
  v_reversal  bigint;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtext('pf_account:' || NEW.account_id::text));
  SELECT a.employee_id INTO v_employee FROM hr.pf_accounts a WHERE a.id = NEW.account_id;

  v_balance := hr.pf_balance(NEW.account_id, NEW.settlement_date);
  SELECT coalesce(sum(CASE l.entry_side WHEN 'credit' THEN l.amount_poisha ELSE -l.amount_poisha END), 0)::bigint
    INTO v_total
    FROM hr.pf_ledger l WHERE l.account_id = NEW.account_id;
  SELECT coalesce(sum(x.approved_poisha - x.recovered_poisha), 0)::bigint INTO v_advance
    FROM hr.pf_advances x
   WHERE x.account_id = NEW.account_id
     AND x.advance_kind = ANY (c_refundable)
     AND x.status IN ('approved', 'disbursed');
  SELECT coalesce(sum(o.liability_amount_poisha - o.liability_recovered_poisha), 0)::bigint INTO v_liability
    FROM hr.observation_persons o
   WHERE o.employee_id = v_employee
     AND o.liability_amount_poisha IS NOT NULL;
  IF v_balance <> NEW.balance_poisha OR v_total <> v_balance
     OR v_advance <> NEW.outstanding_advance_poisha OR v_liability <> NEW.liability_poisha THEN
    RAISE EXCEPTION 'The PF ledger, advances or liabilities changed since settlement % was proposed; refresh it with hr.propose_pf_final_settlement',
      NEW.id
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.interest_to_date_poisha > 0 THEN
    INSERT INTO hr.pf_ledger (account_id, entry_date, entry_kind, entry_side, amount_poisha,
                              settlement_id, remarks)
    VALUES (NEW.account_id, NEW.settlement_date, 'final_interest', 'credit', NEW.interest_to_date_poisha,
            NEW.id, 'PF final settlement: interest to date');
  END IF;
  v_reversal := least(NEW.outstanding_advance_poisha + NEW.liability_poisha,
                      NEW.balance_poisha + NEW.interest_to_date_poisha);
  IF v_reversal > 0 THEN
    INSERT INTO hr.pf_ledger (account_id, entry_date, entry_kind, entry_side, amount_poisha,
                              settlement_id, remarks)
    VALUES (NEW.account_id, NEW.settlement_date, 'reversal', 'debit', v_reversal,
            NEW.id, 'PF final settlement: outstanding advance and liability');
  END IF;
  IF NEW.net_payable_poisha > 0 THEN
    INSERT INTO hr.pf_ledger (account_id, entry_date, entry_kind, entry_side, amount_poisha,
                              settlement_id, remarks)
    VALUES (NEW.account_id, NEW.settlement_date, 'final_payment', 'debit', NEW.net_payable_poisha,
            NEW.id, 'PF final settlement: payment');
  END IF;

  IF hr.pf_balance(NEW.account_id, 'infinity'::date) <> 0 THEN
    RAISE EXCEPTION 'PF final settlement % does not bring the balance to 0', NEW.id
      USING ERRCODE = 'check_violation';
  END IF;
  UPDATE hr.pf_accounts SET status = 'settled', settled_on = NEW.settlement_date WHERE id = NEW.account_id;
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_pf_settlement_approve_effects AFTER UPDATE ON hr.pf_final_settlements
  FOR EACH ROW WHEN (OLD.status = 'draft' AND NEW.status = 'approved')
  EXECUTE FUNCTION hr.pf_settlement_approve_effects();

-- =====================================================================================
-- G. Views (RLS applies through security_invoker)
-- =====================================================================================

-- Index register: one row per account with the employee's current name, parents and
-- spouse, current designation, date of birth, joining date, first posting office, entry
-- date (opened_on), home district and comments (remarks).
CREATE VIEW hr.v_pf_index_register WITH (security_invoker = true) AS
SELECT a.id                AS account_id,
       a.employee_id,
       a.index_no,
       a.alphabet,
       a.folio_no,
       e.employee_no,
       nm.name_en,
       nm.name_bn,
       nm.father_name_en,
       nm.mother_name_en,
       nm.spouse_name_en,
       d.short_name        AS designation_short,
       d.name_en           AS designation,
       e.date_of_birth,
       e.joining_date,
       fo.name_en          AS first_posting_office,
       a.opened_on         AS entry_date,
       gd.name_en          AS home_district,
       a.status,
       a.remarks           AS comments
  FROM hr.pf_accounts a
  JOIN hr.employees e            ON e.id = a.employee_id
  JOIN hr.offices fo             ON fo.id = a.first_posting_office_id
  LEFT JOIN hr.designations d    ON d.id = e.current_designation_id
  LEFT JOIN hr.geo_districts gd  ON gd.id = e.home_district_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to);

-- Ledger rows with the running balance per account (date order, then entry order).
CREATE VIEW hr.v_pf_ledger WITH (security_invoker = true) AS
SELECT l.id                AS entry_id,
       l.account_id,
       a.index_no,
       l.entry_date,
       l.half_key,
       l.entry_kind,
       l.entry_side,
       l.amount_poisha,
       CASE l.entry_side WHEN 'credit' THEN l.amount_poisha ELSE 0 END AS credit_poisha,
       CASE l.entry_side WHEN 'debit'  THEN l.amount_poisha ELSE 0 END AS debit_poisha,
       sum(CASE l.entry_side WHEN 'credit' THEN l.amount_poisha ELSE -l.amount_poisha END)
         OVER (PARTITION BY l.account_id ORDER BY l.entry_date, l.created_at, l.id
               ROWS UNBOUNDED PRECEDING)::bigint AS running_balance_poisha,
       l.office_id,
       o.name_en           AS office_name,
       l.remarks,
       l.created_at
  FROM hr.pf_ledger l
  JOIN hr.pf_accounts a  ON a.id = l.account_id
  LEFT JOIN hr.offices o ON o.id = l.office_id;

-- Balancing register: one row per account and half-year, under the office taken from
-- the account's office-tagged ledger rows of that half (the chart office; the latest
-- one if there are several). The figures cover all of the account's rows in the half:
--   previous_balance = balance before the half starts,
--   contribution     = contribution + arrear credits,
--   advance          = advance debits,
--   debit / credit   = all debits / credits,
--   interest         = interest credits,
--   final_balance    = previous_balance + credit - debit.
CREATE VIEW hr.v_pf_balancing_register WITH (security_invoker = true) AS
WITH halves AS (
  SELECT l.account_id,
         l.half_key,
         lower(hr.pf_half_range(l.half_key)) AS half_start,
         sum(CASE WHEN l.entry_kind IN ('contribution', 'arrear') THEN l.amount_poisha ELSE 0 END)::bigint
                                                                  AS contribution_poisha,
         sum(CASE WHEN l.entry_kind = 'advance' THEN l.amount_poisha ELSE 0 END)::bigint AS advance_poisha,
         sum(CASE WHEN l.entry_side = 'debit'  THEN l.amount_poisha ELSE 0 END)::bigint AS debit_poisha,
         sum(CASE WHEN l.entry_side = 'credit' THEN l.amount_poisha ELSE 0 END)::bigint AS credit_poisha,
         sum(CASE WHEN l.entry_kind = 'interest' THEN l.amount_poisha ELSE 0 END)::bigint AS interest_poisha
    FROM hr.pf_ledger l
   GROUP BY l.account_id, l.half_key
), running AS (
  SELECT h.*,
         sum(h.credit_poisha - h.debit_poisha)
           OVER (PARTITION BY h.account_id ORDER BY h.half_start ROWS UNBOUNDED PRECEDING)::bigint
           AS final_balance_poisha
    FROM halves h
), office_of AS (
  SELECT DISTINCT ON (l.account_id, l.half_key) l.account_id, l.half_key, l.office_id
    FROM hr.pf_ledger l
   WHERE l.office_id IS NOT NULL
   ORDER BY l.account_id, l.half_key, l.created_at DESC, l.id DESC
)
SELECT oo.office_id,
       o.name_en                                         AS office_name,
       a.alphabet,
       r.half_key,
       a.folio_no,
       a.index_no,
       r.account_id,
       nm.name_en                                        AS employee_name,
       (r.final_balance_poisha - r.credit_poisha + r.debit_poisha)::bigint AS previous_balance_poisha,
       r.contribution_poisha,
       r.advance_poisha,
       r.debit_poisha,
       r.credit_poisha,
       r.final_balance_poisha,
       r.interest_poisha
  FROM running r
  JOIN office_of oo ON oo.account_id = r.account_id AND oo.half_key = r.half_key
  JOIN hr.offices o      ON o.id = oo.office_id
  JOIN hr.pf_accounts a  ON a.id = r.account_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = a.employee_id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to);

-- Statement per account: balance, available, open refundable advance outstanding and
-- the last interest credit.
CREATE VIEW hr.v_pf_statement WITH (security_invoker = true) AS
SELECT a.id                                   AS account_id,
       a.employee_id,
       a.index_no,
       nm.name_en                             AS employee_name,
       a.status,
       hr.pf_balance(a.id, current_date)      AS balance_poisha,
       hr.pf_available(a.id, current_date)    AS available_poisha,
       coalesce(adv.open_poisha, 0)::bigint   AS open_advance_poisha,
       li.entry_date                          AS last_interest_date,
       li.amount_poisha                       AS last_interest_poisha
  FROM hr.pf_accounts a
  LEFT JOIN LATERAL (SELECT sum(x.approved_poisha - x.recovered_poisha) AS open_poisha
                       FROM hr.pf_advances x
                      WHERE x.account_id = a.id
                        AND x.advance_kind IN ('refundable', 'refundable_medical_house')
                        AND x.status IN ('approved', 'disbursed')) adv ON true
  LEFT JOIN LATERAL (SELECT l.entry_date, l.amount_poisha
                       FROM hr.pf_ledger l
                      WHERE l.account_id = a.id AND l.entry_kind = 'interest'
                      ORDER BY l.entry_date DESC, l.created_at DESC
                      LIMIT 1) li ON true
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = a.employee_id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to);

-- Date-wise PF payment list: disbursed advances and paid final settlements.
CREATE VIEW hr.v_pf_payments WITH (security_invoker = true) AS
SELECT 'advance'::text       AS payment_kind,
       x.id                  AS source_id,
       x.account_id,
       a.index_no,
       nm.name_en            AS employee_name,
       x.disbursed_on        AS payment_date,
       x.approved_poisha     AS amount_poisha,
       x.advance_kind        AS detail,
       NULL::text            AS payment_ref
  FROM hr.pf_advances x
  JOIN hr.pf_accounts a ON a.id = x.account_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = a.employee_id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to)
 WHERE x.status IN ('disbursed', 'closed')
UNION ALL
SELECT 'final_settlement'::text,
       s.id,
       s.account_id,
       a.index_no,
       nm.name_en,
       s.paid_on,
       s.net_payable_poisha,
       s.reason,
       s.payment_ref
  FROM hr.pf_final_settlements s
  JOIN hr.pf_accounts a ON a.id = s.account_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = a.employee_id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to)
 WHERE s.status = 'paid';

-- =====================================================================================
-- H. Row-level security
-- =====================================================================================

ALTER TABLE hr.pf_accounts            ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pf_accounts            FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pf_contribution_rates  ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pf_contribution_rates  FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pf_liens               ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pf_liens               FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pf_advances            ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pf_advances            FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pf_charts              ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pf_charts              FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pf_chart_lines         ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pf_chart_lines         FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pf_interest_runs       ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pf_interest_runs       FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pf_interest_lines      ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pf_interest_lines      FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pf_final_settlements   ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pf_final_settlements   FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pf_settlement_payees   ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pf_settlement_payees   FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pf_ledger              ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pf_ledger              FORCE ROW LEVEL SECURITY;

CREATE POLICY owner_all ON hr.pf_accounts           FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pf_contribution_rates FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pf_liens              FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pf_advances           FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pf_charts             FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pf_chart_lines        FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pf_interest_runs      FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pf_interest_lines     FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pf_final_settlements  FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pf_settlement_payees  FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pf_ledger             FOR ALL TO rakub_owner USING (true) WITH CHECK (true);

-- Accounts: provident_fund view and the employee visible, or the user's own account.
-- Insert: create and the employee visible. Update: edit and the employee visible.
CREATE POLICY pf_accounts_select ON hr.pf_accounts FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('provident_fund', 'view')) AND hr.can_see_employee(employee_id))
         OR employee_id = (SELECT hr.current_employee_id()));
CREATE POLICY pf_accounts_insert ON hr.pf_accounts FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('provident_fund', 'create')) AND hr.can_see_employee(employee_id));
CREATE POLICY pf_accounts_update ON hr.pf_accounts FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('provident_fund', 'edit')) AND hr.can_see_employee(employee_id))
  WITH CHECK ((SELECT hr.has_permission('provident_fund', 'edit')) AND hr.can_see_employee(employee_id));

-- Tables owned by an account: read when the account is visible (the account policy
-- above applies inside the EXISTS).
CREATE POLICY pf_contribution_rates_select ON hr.pf_contribution_rates FOR SELECT TO rakub_app, rakub_report
  USING (EXISTS (SELECT 1 FROM hr.pf_accounts a WHERE a.id = account_id));
CREATE POLICY pf_contribution_rates_insert ON hr.pf_contribution_rates FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('provident_fund', 'create'))
              AND EXISTS (SELECT 1 FROM hr.pf_accounts a WHERE a.id = account_id));
CREATE POLICY pf_contribution_rates_update ON hr.pf_contribution_rates FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('provident_fund', 'edit'))
         AND EXISTS (SELECT 1 FROM hr.pf_accounts a WHERE a.id = account_id))
  WITH CHECK ((SELECT hr.has_permission('provident_fund', 'edit'))
              AND EXISTS (SELECT 1 FROM hr.pf_accounts a WHERE a.id = account_id));

CREATE POLICY pf_liens_select ON hr.pf_liens FOR SELECT TO rakub_app, rakub_report
  USING (EXISTS (SELECT 1 FROM hr.pf_accounts a WHERE a.id = account_id));
CREATE POLICY pf_liens_insert ON hr.pf_liens FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('provident_fund', 'create'))
              AND EXISTS (SELECT 1 FROM hr.pf_accounts a WHERE a.id = account_id));
CREATE POLICY pf_liens_update ON hr.pf_liens FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('provident_fund', 'edit'))
         AND EXISTS (SELECT 1 FROM hr.pf_accounts a WHERE a.id = account_id))
  WITH CHECK ((SELECT hr.has_permission('provident_fund', 'edit'))
              AND EXISTS (SELECT 1 FROM hr.pf_accounts a WHERE a.id = account_id));

-- Advances: insert with create; update with edit or approve (the trigger decides which
-- step each may take).
CREATE POLICY pf_advances_select ON hr.pf_advances FOR SELECT TO rakub_app, rakub_report
  USING (EXISTS (SELECT 1 FROM hr.pf_accounts a WHERE a.id = account_id));
CREATE POLICY pf_advances_insert ON hr.pf_advances FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('provident_fund', 'create'))
              AND EXISTS (SELECT 1 FROM hr.pf_accounts a WHERE a.id = account_id));
CREATE POLICY pf_advances_update ON hr.pf_advances FOR UPDATE TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('provident_fund', 'create')) OR (SELECT hr.has_permission('provident_fund', 'edit'))
          OR (SELECT hr.has_permission('provident_fund', 'approve')))
         AND EXISTS (SELECT 1 FROM hr.pf_accounts a WHERE a.id = account_id))
  WITH CHECK (((SELECT hr.has_permission('provident_fund', 'create')) OR (SELECT hr.has_permission('provident_fund', 'edit'))
               OR (SELECT hr.has_permission('provident_fund', 'approve')))
              AND EXISTS (SELECT 1 FROM hr.pf_accounts a WHERE a.id = account_id));

-- Charts: provident_fund view and the office in scope. Insert: create and the office in
-- scope. Update: create, edit or approve and the office in scope.
CREATE POLICY pf_charts_select ON hr.pf_charts FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('provident_fund', 'view')) AND hr.can_see_office(office_id));
CREATE POLICY pf_charts_insert ON hr.pf_charts FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('provident_fund', 'create')) AND hr.can_see_office(office_id));
CREATE POLICY pf_charts_update ON hr.pf_charts FOR UPDATE TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('provident_fund', 'create')) OR (SELECT hr.has_permission('provident_fund', 'edit'))
          OR (SELECT hr.has_permission('provident_fund', 'approve')))
         AND hr.can_see_office(office_id))
  WITH CHECK (((SELECT hr.has_permission('provident_fund', 'create')) OR (SELECT hr.has_permission('provident_fund', 'edit'))
               OR (SELECT hr.has_permission('provident_fund', 'approve')))
              AND hr.can_see_office(office_id));

-- Chart lines: read when the chart is visible. Insert/update: create or edit, the chart
-- visible and the account visible.
CREATE POLICY pf_chart_lines_select ON hr.pf_chart_lines FOR SELECT TO rakub_app, rakub_report
  USING (EXISTS (SELECT 1 FROM hr.pf_charts c WHERE c.id = chart_id));
CREATE POLICY pf_chart_lines_insert ON hr.pf_chart_lines FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (((SELECT hr.has_permission('provident_fund', 'create')) OR (SELECT hr.has_permission('provident_fund', 'edit')))
              AND EXISTS (SELECT 1 FROM hr.pf_charts c WHERE c.id = chart_id)
              AND EXISTS (SELECT 1 FROM hr.pf_accounts a WHERE a.id = account_id));
CREATE POLICY pf_chart_lines_update ON hr.pf_chart_lines FOR UPDATE TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('provident_fund', 'create')) OR (SELECT hr.has_permission('provident_fund', 'edit')))
         AND EXISTS (SELECT 1 FROM hr.pf_charts c WHERE c.id = chart_id)
         AND EXISTS (SELECT 1 FROM hr.pf_accounts a WHERE a.id = account_id))
  WITH CHECK (((SELECT hr.has_permission('provident_fund', 'create')) OR (SELECT hr.has_permission('provident_fund', 'edit')))
              AND EXISTS (SELECT 1 FROM hr.pf_charts c WHERE c.id = chart_id)
              AND EXISTS (SELECT 1 FROM hr.pf_accounts a WHERE a.id = account_id));

-- Interest runs: read with provident_fund view. Insert: create. Update: edit or approve.
CREATE POLICY pf_interest_runs_select ON hr.pf_interest_runs FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('provident_fund', 'view')));
CREATE POLICY pf_interest_runs_insert ON hr.pf_interest_runs FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('provident_fund', 'create')));
CREATE POLICY pf_interest_runs_update ON hr.pf_interest_runs FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('provident_fund', 'edit')) OR (SELECT hr.has_permission('provident_fund', 'approve')))
  WITH CHECK ((SELECT hr.has_permission('provident_fund', 'edit')) OR (SELECT hr.has_permission('provident_fund', 'approve')));

-- Interest lines: read when the account is visible. Written only by
-- hr.calculate_pf_interest (no insert or update policy for the app).
CREATE POLICY pf_interest_lines_select ON hr.pf_interest_lines FOR SELECT TO rakub_app, rakub_report
  USING (EXISTS (SELECT 1 FROM hr.pf_accounts a WHERE a.id = account_id));

-- Settlements: read when the account is visible. Created only by
-- hr.propose_pf_final_settlement; update with create, edit or approve.
CREATE POLICY pf_final_settlements_select ON hr.pf_final_settlements FOR SELECT TO rakub_app, rakub_report
  USING (EXISTS (SELECT 1 FROM hr.pf_accounts a WHERE a.id = account_id));
CREATE POLICY pf_final_settlements_update ON hr.pf_final_settlements FOR UPDATE TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('provident_fund', 'create')) OR (SELECT hr.has_permission('provident_fund', 'edit'))
          OR (SELECT hr.has_permission('provident_fund', 'approve')))
         AND EXISTS (SELECT 1 FROM hr.pf_accounts a WHERE a.id = account_id))
  WITH CHECK (((SELECT hr.has_permission('provident_fund', 'create')) OR (SELECT hr.has_permission('provident_fund', 'edit'))
               OR (SELECT hr.has_permission('provident_fund', 'approve')))
              AND EXISTS (SELECT 1 FROM hr.pf_accounts a WHERE a.id = account_id));

-- Payees: read when the settlement is visible. Written only by
-- hr.propose_pf_final_settlement.
CREATE POLICY pf_settlement_payees_select ON hr.pf_settlement_payees FOR SELECT TO rakub_app, rakub_report
  USING (EXISTS (SELECT 1 FROM hr.pf_final_settlements s WHERE s.id = settlement_id));

-- Ledger: read when the account is visible. Insert: approve and the account visible
-- (the trigger allows only opening and adjustment). No update policy.
CREATE POLICY pf_ledger_select ON hr.pf_ledger FOR SELECT TO rakub_app, rakub_report
  USING (EXISTS (SELECT 1 FROM hr.pf_accounts a WHERE a.id = account_id));
CREATE POLICY pf_ledger_insert ON hr.pf_ledger FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('provident_fund', 'approve'))
              AND EXISTS (SELECT 1 FROM hr.pf_accounts a WHERE a.id = account_id));

-- =====================================================================================
-- Grants
-- =====================================================================================

-- Default privileges gave rakub_app INSERT and UPDATE on the views too; they are read-only.
REVOKE INSERT, UPDATE ON hr.v_pf_index_register, hr.v_pf_ledger, hr.v_pf_balancing_register,
                         hr.v_pf_statement, hr.v_pf_payments FROM rakub_app;
GRANT SELECT ON hr.v_pf_index_register, hr.v_pf_ledger, hr.v_pf_balancing_register,
                hr.v_pf_statement, hr.v_pf_payments TO rakub_app, rakub_report;

-- The ledger is append-only. Without an UPDATE policy an UPDATE by rakub_app would
-- silently match no rows (RLS), so the privilege is revoked: any UPDATE fails with
-- permission denied. trg_20_pf_ledger also rejects UPDATE by anyone else.
REVOKE UPDATE ON hr.pf_ledger FROM rakub_app;

GRANT EXECUTE ON FUNCTION hr.pf_half_key(date)                     TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.pf_half_range(text)                   TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.pf_balance(uuid, date)                TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.pf_available(uuid, date)              TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.pf_advance_eligible(uuid, text, date) TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.calculate_pf_interest(uuid)           TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.propose_pf_final_settlement(uuid, date) TO rakub_app;
-- Trigger functions: no grants.

SELECT hr.assert_rls_conventions();

COMMIT;

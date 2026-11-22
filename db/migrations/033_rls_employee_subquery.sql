-- 033_rls_employee_subquery.sql
-- Follow-up to 032. PostgreSQL never inlines a SQL function whose body has a sub-query,
-- so 032's new hr.can_see_employee body ran its whole "IN (SELECT ...)" on every call,
-- which made row-by-row callers slower. This migration:
--   1. restores hr.can_see_employee to its Step 05 body (one primary-key probe per call),
--      for functions and checks that test one employee at a time;
--   2. rewrites the USING clause of every policy that calls hr.can_see_employee(col) to
--      the equivalent "(col IN (SELECT id FROM hr.employees))". As a sub-query inside the
--      policy the planner can hash the visible employee ids once per query for lists, or
--      probe one id at a time for single records. Visibility is unchanged: both forms
--      follow the hr.employees policies (whose per-row cost 032 removed).
-- WITH CHECK clauses (single-row writes) are left as they are.

BEGIN;

CREATE OR REPLACE FUNCTION hr.can_see_employee(p_employee_id uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  SELECT EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = p_employee_id)
$$;

DO $$
DECLARE
  r       record;
  v_using text;
  v_n     integer := 0;
BEGIN
  FOR r IN
    SELECT p.polname, p.polrelid::regclass AS tbl, pg_get_expr(p.polqual, p.polrelid) AS qual
      FROM pg_policy p
     WHERE p.polqual IS NOT NULL
       AND pg_get_expr(p.polqual, p.polrelid) ~ 'hr\.can_see_employee\('
  LOOP
    v_using := regexp_replace(r.qual,
                              'hr\.can_see_employee\(([a-z_][a-z0-9_.]*)\)',
                              '(\1 IN (SELECT cse.id FROM hr.employees cse))',
                              'g');
    IF v_using ~ 'can_see_employee' THEN
      RAISE EXCEPTION 'policy % on %: unexpected can_see_employee call left: %', r.polname, r.tbl, v_using;
    END IF;
    EXECUTE format('ALTER POLICY %I ON %s USING (%s)', r.polname, r.tbl, v_using);
    v_n := v_n + 1;
  END LOOP;
  RAISE NOTICE '033: % policy USING clauses rewritten', v_n;
END
$$;

SELECT hr.assert_rls_conventions();

COMMIT;

-- 032_rls_list_speed.sql
-- Row-level security speed-up for large lists (Step 33 rule: an employee list page over
-- 5,000 employees in under 300 ms). Same visibility as before; only how it is computed
-- changes.
--
-- 1. hr.can_see_employee is used by the policies of almost every employee-related table.
--    Its SET search_path clause stopped PostgreSQL from inlining it, so each row ran its
--    own sub-query (with the hr.employees policies inside). Without the SET clause, and
--    written as "id IN (SELECT ...)", the planner inlines it and either probes one
--    employee (single-record reads) or hashes the visible employee ids once per query
--    (lists). The body is fully schema-qualified and SECURITY INVOKER, so it does not
--    depend on search_path.
-- 2. The hr.employees SELECT policies called SECURITY DEFINER functions per row
--    (hr.can_see_office, hr.has_incoming_order). They now compare against arrays that are
--    computed once per query (init plans): hr.visible_office_ids() and
--    hr.incoming_order_employee_ids().

BEGIN;

CREATE OR REPLACE FUNCTION hr.can_see_employee(p_employee_id uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY INVOKER
AS $$
  SELECT coalesce(p_employee_id IN (SELECT e.id FROM hr.employees e), false)
$$;

-- Offices the current user can see through their own-office and office-tree scopes, as
-- one array. All-offices users are handled by hr.has_all_offices() in the policy.
CREATE FUNCTION hr.visible_office_ids(p_user_id uuid DEFAULT hr.current_user_id()) RETURNS uuid[]
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT coalesce(array_agg(s.id), '{}'::uuid[]) FROM hr.user_scope_offices(p_user_id) AS s (id)
$$;

-- Employees with an issued or released transfer / promotion order into an office the
-- current user can see (the receiving office sees them before joining). Same rule as
-- hr.has_incoming_order, for all employees at once.
CREATE FUNCTION hr.incoming_order_employee_ids() RETURNS uuid[]
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT coalesce(array_agg(DISTINCT x.employee_id), '{}'::uuid[])
    FROM (SELECT t.employee_id, t.to_office_id
            FROM hr.transfer_orders t
           WHERE t.status IN ('issued', 'released')
          UNION ALL
          SELECT p.employee_id, p.to_office_id
            FROM hr.promotion_orders p
           WHERE p.status IN ('issued', 'released')) x
   WHERE hr.can_see_office(x.to_office_id)
$$;

REVOKE ALL ON FUNCTION hr.visible_office_ids(uuid)       FROM PUBLIC;
REVOKE ALL ON FUNCTION hr.incoming_order_employee_ids()  FROM PUBLIC;
GRANT EXECUTE ON FUNCTION hr.visible_office_ids(uuid)      TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.incoming_order_employee_ids() TO rakub_app, rakub_report;

ALTER POLICY employees_select ON hr.employees
  USING (id = (SELECT hr.current_employee_id())
         OR ((SELECT hr.has_permission('employee_records', 'view'))
             AND ((SELECT hr.has_all_offices())
                  OR COALESCE(current_office_id, appointed_office_id)
                       = ANY ((SELECT hr.visible_office_ids())::uuid[]))));

ALTER POLICY incoming_order ON hr.employees
  USING (id = ANY ((SELECT hr.incoming_order_employee_ids())::uuid[]));

SELECT hr.assert_rls_conventions();

COMMIT;

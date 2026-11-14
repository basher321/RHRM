# 07 - Joining and release (M02)

Purpose
Record the events that move people: appointment and first joining, transfer orders,
promotion orders and charge handover. A joining automatically writes the posting
history so the employee's current office, designation and post are always correct.

Scope
Exactly these files:
1. db/migrations/007_joining_release.sql - RLS hardening and everything in Contract.
2. db/seed/sample/107_sample_orders.sql - a few SAMPLE appointments, transfers,
   promotions and handovers for sample employees, in different statuses. Safe to run twice.
3. db/tests/t53..t61 - one file per acceptance criterion.
No service book view (step 08), no transfer proposals or stay requests from employees
(step 09), no pay changes (step 12).

Contract

Part A - RLS hardening (applies to every table in schema hr that has RLS enabled)
- ALTER every existing policy so it applies TO rakub_app, rakub_report (not PUBLIC).
- Add policy owner_all FOR ALL TO rakub_owner USING (true) WITH CHECK (true).
- Function hr.assert_rls_conventions() RETURNS void, owner-only: raises an error naming
  any hr table with RLS that lacks owner_all, has a policy TO PUBLIC, or is not FORCE.
  Called at the end of this and every later migration.

Part B - shared order rules
All order tables: uuid id PK, created_at, updated_at, standard triggers attached,
default privileges (no DELETE for rakub_app), plus
  created_by uuid NOT NULL DEFAULT hr.current_user_id() -> hr.app_users,
  issued_by uuid NULL -> hr.app_users, issued_at timestamptz NULL,
  order_no TEXT NOT NULL UNIQUE (filled by trigger from hr.next_number('office_order_no')
  when not given), order_date DATE NOT NULL, letter_document_id uuid NULL -> hr.documents,
  cancel_reason TEXT NULL, comments TEXT NULL.
Status changes are checked by a BEFORE UPDATE trigger against the allowed transitions
listed per table; any other change of status is rejected with an error naming both
statuses. A row in a final status (joined, cancelled, stayed, lapsed, completed) can
never change again.
Issuing (draft -> issued) requires: the current user has 'approve' on the order's
resource, is not created_by, and can see the employee; sets issued_by and issued_at.

Part C - hr.appointments (resource service_events)
  appointment_no = order_no, candidate_name_en TEXT NOT NULL, candidate_name_bn TEXT NULL,
  father_name_en TEXT NOT NULL, address_text TEXT NOT NULL,
  office_id NOT NULL -> hr.offices (place of posting), department_id NULL,
  designation_id NOT NULL, post_id NOT NULL, class_id NOT NULL -> hr.employee_classes,
  join_by_date DATE NOT NULL, employee_id uuid NULL -> hr.employees,
  joined_on DATE NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','issued','joined','cancelled','lapsed')).
  Transitions: draft->issued, draft->cancelled, issued->joined, issued->cancelled, issued->lapsed.
  On issued->joined (requires employee_id and joined_on; the employee's
  appointed_office_id must equal office_id; joined_on >= order_date): insert the first
  posting (source 'appointment'), a status row 'employed' and a class row, all from
  joined_on, and set the employee's joining_date to joined_on if it differs.
  Post must allow the office level.

Part D - hr.transfer_orders (resource transfers)
  employee_id NOT NULL, from_office_id, from_post_id, from_designation_id (snapshot,
  filled by trigger from the posting valid on order_date when status becomes issued),
  to_office_id NOT NULL, to_department_id NULL, to_post_id NOT NULL,
  to_designation_id NULL (NULL = unchanged), reason TEXT NULL,
  release_date DATE NULL, release_document_id uuid NULL, joined_on DATE NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','issued','released',
     'joined','stayed','cancelled')).
  Transitions: draft->issued, draft->cancelled, issued->released, issued->stayed,
  issued->cancelled, released->joined, released->cancelled.
  Rules: to_office_id <> from office; to post allowed at to office level; employee's
  current status kind must be 'active' when issued; release_date >= order_date;
  joined_on >= release_date; at most one order per employee in status issued or
  released (partial unique index, across transfer AND promotion orders - use a shared
  check trigger).
  On released->joined: close the current posting with effective_to = joined_on - 1 and
  insert a new posting from joined_on (source 'transfer', office/post/department from
  the order, designation = to_designation_id or the current one).

Part E - hr.promotion_orders (resource promotions)
  employee_id NOT NULL, from_designation_id, from_post_id, from_office_id (snapshot as
  above), to_designation_id NOT NULL, to_post_id NOT NULL, to_office_id NOT NULL,
  to_department_id NULL, promotion_effective_date DATE NOT NULL (seniority date),
  release_date DATE NULL, joined_on DATE NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','issued','released',
     'joined','cancelled')).
  Transitions: draft->issued, draft->cancelled, issued->released, issued->joined
  (promotion in the same office needs no release), issued->cancelled,
  released->joined, released->cancelled.
  Rules: to_designation rank_order must be smaller (more senior) than the current
  designation's; to post allowed at to office level; status kind 'active'; same
  one-open-order rule as transfers. If to_office differs from the current office, a
  release is required before joining.
  On joining: close and open postings as for transfers, source 'promotion'.

Part F - hr.charge_handovers (resource service_events)
  office_id NOT NULL, post_id NOT NULL, handed_over_by uuid NOT NULL -> hr.employees,
  taken_over_by uuid NOT NULL -> hr.employees, handover_date DATE NOT NULL,
  transfer_order_id uuid NULL, promotion_order_id uuid NULL, remarks TEXT NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','completed','cancelled')),
  completed_at timestamptz NULL.
  CHECK (handed_over_by <> taken_over_by); CHECK (num_nonnulls(transfer_order_id,
  promotion_order_id) <= 1). Transitions: draft->completed, draft->cancelled.
  (No created_by/issued_by maker-checker on handovers; order_no not used.)

Side effects (postings, status rows, class rows) are written by SECURITY DEFINER
trigger functions owned by rakub_owner, which first check that the current user has
'edit' on the order's resource and can see either the employee or the order's target
office. They then call hr.refresh_employee_current for that employee.

Row-level security (ENABLE, FORCE, policies TO rakub_app, rakub_report + owner_all):
- appointments: SELECT/INSERT/UPDATE when can_see_office(office_id) and the matching
  permission on service_events.
- transfer_orders and promotion_orders: SELECT when can_see_employee(employee_id) OR
  can_see_office(to_office_id); INSERT when can_see_employee and 'create'; UPDATE when
  (can_see_employee OR can_see_office(to_office_id)) and 'edit'.
- charge_handovers: SELECT/INSERT/UPDATE when can_see_office(office_id) and the
  matching permission on service_events.
- hr.employees gains one more SELECT policy, incoming_order: the employee has a
  transfer or promotion order in status issued or released whose to_office_id the
  user can see (checked by SECURITY DEFINER function hr.has_incoming_order(employee_id)).

View hr.v_open_orders (security_invoker): every transfer and promotion order not in a
final status, with employee name, from/to office names, status and days open.

Functional rules
- Postings are only ever created by these events (or by HR correction with source
  'correction'); orders never edit a posting except to close it on joining.
- Maker and checker of an order are different users.
- The receiving office can see an incoming employee from issue until joining; after
  joining only the new office's scope sees the employee.
- Nothing is deleted; cancelled and stayed orders remain.

Edge cases
- Maker issues their own order -> rejected.
- Transfer to the same office -> rejected.
- A second open order for the same employee (transfer or promotion) -> rejected.
- Issuing a transfer for an employee on PRL or suspended -> rejected.
- Joining before release_date, or released->joined without release_date -> rejected.
- Promotion to an equal or junior designation -> rejected.
- Same-office promotion going issued->joined directly -> allowed; different-office
  promotion going issued->joined -> rejected.
- Changing anything on a joined order -> rejected.
- Appointment joining by an employee whose appointed office differs -> rejected.
- Handover where giver and taker are the same -> rejected.

Non-functional rules
- hr.assert_rls_conventions() passes at the end of migration 007.
- Joining runs in one transaction: if any side effect fails, nothing changes.

Acceptance criteria (run as rakub_app; tests create their own offices, users with
roles, employees and orders inside BEGIN ... ROLLBACK; app.user_id switches between
maker, checker and office users)
t53_rls_conventions hr.assert_rls_conventions() succeeds; the catalog shows no hr
                    policy TO PUBLIC and owner_all on every RLS table.
t54_appointment     An appointment goes draft -> issued (by a checker) -> joined;
                    joining creates the first posting, 'employed' status and class
                    rows; joining a cancelled appointment fails.
t55_order_checker   The maker cannot issue; a user without approve cannot issue; a
                    checker can, and issued_by / issued_at are set.
t56_transfer_flow   draft -> issued -> released -> joined: old posting ends the day
                    before joining, new posting starts on joined_on,
                    current_office_id changes; the receiving office user sees the
                    employee after issue; the old office user no longer sees the
                    employee after joining.
t57_transfer_rules  Same-office transfer, a second open order, a PRL employee, joining
                    before release and a post not allowed at the target level all fail.
t58_promotion       Promotion to a junior designation fails; a same-office promotion
                    joins directly and the new posting has source 'promotion' and the
                    new designation; a cross-office promotion without release fails.
t59_final_states    Stay and cancel work before joining; any update to a joined,
                    stayed or cancelled order fails; an invalid transition names both
                    statuses in the error.
t60_handover        Giver = taker fails; completing a handover works; a completed
                    handover cannot change.
t61_snapshot        On issue, from_office/post/designation are filled from the posting
                    valid on order_date; v_open_orders lists the order with its days open.
Each test prints 'OK tNN_name' when it passes and raises an error naming the test
when it fails.

Assumptions
- Steps 01-06 are applied and tests t01-t52 pass.
- Transfer proposals from employees, the 3-year list and stay requests are step 09.
- Pay effects of promotion (fixation) are step 12.

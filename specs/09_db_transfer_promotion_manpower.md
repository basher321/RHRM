# 09 - Transfer requests, promotion cycles and manpower (M04, M05, M06)

Purpose
Give HR the planning side of transfer and promotion: sanctioned posts and vacancies,
employee transfer and stay requests, the 3-years-in-one-place list, half-yearly
promotion cycles with eligible candidates and seniority, and the manpower statements
named in the specification.

Scope
Exactly these files:
1. db/migrations/009_transfer_promotion_manpower.sql - everything in Contract; ends
   with SELECT hr.assert_rls_conventions().
2. db/seed/009_parameters.sql - parameter long_stay_years = 3 (functional, integer,
   effective 2000-01-01). Safe to run twice.
3. db/seed/sample/109_sample_planning.sql - SAMPLE sanctioned posts for the sample
   offices, a few transfer/stay requests and one December promotion cycle. Safe to
   run twice.
4. db/tests/t71..t79 - one file per acceptance criterion.
No ACR (step 10), no pay (step 12).

Contract
All tables: uuid id PK, created_at, updated_at, standard triggers, default privileges
(no DELETE for rakub_app), RLS per CLAUDE.md (TO rakub_app, rakub_report + owner_all).
Views are WITH (security_invoker = true) so employee visibility applies.

A. hr.sanctioned_posts (resource organisation)
  office_id NOT NULL -> hr.offices, post_id NOT NULL -> hr.posts,
  designation_id uuid NULL -> hr.designations (NULL = any designation for that post),
  sanctioned_count SMALLINT NOT NULL CHECK (sanctioned_count > 0),
  order_no TEXT NULL, effective_from, effective_to,
  EXCLUDE no overlap for the same (office_id, post_id, designation_id) - treat NULL
  designation as its own key (use COALESCE to a fixed uuid in the constraint).
  Trigger: the post must allow the office level.
  RLS: SELECT when can_see_office(office_id) (any signed-in role with that scope);
  INSERT/UPDATE need organisation create/edit and can_see_office.

B. hr.v_manpower_position (security_invoker) - for each sanctioned row valid today:
  office, post, designation, sanctioned_count,
  filled = employees whose posting valid today matches office + post (+ designation
  when set), appointment_nature 'substantive', status kind 'active' or 'suspended';
  officiating = same but nature 'officiating', 'current_charge' or 'additional_charge'
  (charge_of_post_id counts for the charged post);
  vacancy = sanctioned_count - filled (negative = surplus).
  Function hr.manpower_position(p_as_of DATE) returns the same rows for any date.
  hr.v_vacancies = rows of v_manpower_position with vacancy > 0.

C. hr.transfer_requests (resource transfers)
  employee_id NOT NULL,
  request_kind TEXT NOT NULL CHECK (request_kind IN ('transfer','stay')),
  desired_office_id uuid NULL -> hr.offices, alternative_office_id uuid NULL -> hr.offices,
  transfer_order_id uuid NULL -> hr.transfer_orders, reason TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'submitted' CHECK (status IN ('submitted','forwarded',
     'accepted','rejected','withdrawn')),
  submitted_by uuid NOT NULL DEFAULT hr.current_user_id() -> hr.app_users,
  forwarded_by uuid NULL, decided_by uuid NULL, decided_at timestamptz NULL,
  decision_note TEXT NULL, resulting_order_id uuid NULL -> hr.transfer_orders.
  CHECKs: kind 'transfer' needs desired_office_id and no transfer_order_id;
  kind 'stay' needs transfer_order_id.
  Rules: desired_office_id differs from the employee's current office; at most one
  request per employee in status submitted/forwarded (partial unique index);
  transitions submitted->forwarded, submitted->withdrawn, submitted->rejected,
  forwarded->accepted, forwarded->rejected, forwarded->withdrawn; final statuses
  never change. Forward needs transfers 'edit'; accept/reject needs transfers
  'approve' and a user other than submitted_by; withdraw only by the employee's own
  user or submitted_by.
  On accepting a 'stay' request: the linked transfer order must be in status
  'issued'; it moves to 'stayed' (via a SECURITY DEFINER function that checks the
  caller holds 'approve' on transfers). A released order cannot be stayed.
  RLS: SELECT when can_see_employee(employee_id); INSERT when employee_id =
  hr.current_employee_id() (no permission needed) OR (can_see_employee and transfers
  'create'); UPDATE when can_see_employee and (transfers 'edit' or own withdrawal).

D. Long stay
  hr.continuous_stay_start(p_employee_id uuid, p_as_of DATE) RETURNS DATE - the
  effective_from of the earliest posting in an unbroken chain of postings at the same
  office as the posting valid on p_as_of (postings at the same office joined end-to-start
  count as one stay, whatever their source).
  hr.long_stay_employees(p_as_of DATE DEFAULT current_date, p_years INTEGER DEFAULT
  NULL) RETURNS TABLE (employee_id, employee_no, name_en, designation, office,
  stay_since DATE, stay_text TEXT) - status kind 'active'; stay of at least p_years
  (default hr.param('long_stay_years')); stay_text uses hr.duration_between.
  Ordered by stay_since. SECURITY INVOKER (RLS applies).

E. Promotion cycles (resource promotions)
  hr.promotion_cycles: cycle_code TEXT UNIQUE NOT NULL (e.g. '2026-12-spo'),
  cycle_year SMALLINT NOT NULL, cycle_month SMALLINT NOT NULL CHECK (cycle_month IN (6, 12)),
  from_designation_id NOT NULL, to_designation_id NOT NULL,
  eligibility_date DATE NOT NULL, min_years_in_designation SMALLINT NOT NULL CHECK (>= 0),
  vacancies_count SMALLINT NOT NULL CHECK (>= 0), board_date DATE NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','open','board_done','closed')).
  Transitions draft->open, open->board_done, board_done->closed (closed never changes).
  CHECK: to_designation rank_order < from_designation rank_order (trigger).
  hr.promotion_candidates: cycle_id NOT NULL, employee_id NOT NULL,
  designation_since DATE NOT NULL, years_in_designation_x100 INTEGER NOT NULL,
  seniority_rank INTEGER NOT NULL, board_marks_x100 INTEGER NULL CHECK (0..10000),
  result TEXT NOT NULL DEFAULT 'pending' CHECK (result IN ('pending','recommended',
     'not_recommended','deferred')),
  promotion_order_id uuid NULL -> hr.promotion_orders, remarks TEXT NULL,
  UNIQUE (cycle_id, employee_id), UNIQUE (cycle_id, seniority_rank).
  Results may change only while the cycle is 'open'; candidates may be added only in
  'draft' or 'open'. Recommended count may not exceed vacancies_count when the cycle
  moves to board_done.
  hr.designation_since(p_employee_id uuid, p_as_of DATE) RETURNS DATE - the start of
  the employee's unbroken holding of the designation valid on p_as_of (for a
  promotion posting use the order's promotion_effective_date when present).
  hr.build_promotion_candidates(p_cycle_id uuid) RETURNS INTEGER - adds every
  employee who on eligibility_date: holds from_designation; has status kind 'active';
  has years in designation >= min_years_in_designation; has no issued punishment of
  kind withholding_promotion or any major punishment with effective_from <=
  eligibility_date and (effective_to IS NULL or >= eligibility_date). Seniority rank
  by designation_since, then joining_date, then date_of_birth, then employee_no.
  Adds only missing employees and renumbers ranks; returns rows added. Needs
  promotions 'edit'; cycle must be draft or open.
  RLS: cycles SELECT for promotions 'view'; candidates SELECT when can_see_employee
  and promotions 'view'; writes need promotions create/edit.

F. Statements (views, security_invoker)
  hr.v_seniority_list: per designation, employees with status kind active, suspended
  or prl, ranked as in E as of today; columns rank, name, designation, office,
  designation_since, joining_date, date_of_birth, age_text.
  hr.v_promotion_information_sheet: candidate rows with name, designation, office,
  highest education (hr.highest_education), home district, date of birth, seniority
  rank, result, remarks.
  hr.v_post_wise_statement: employees grouped by current post with office and
  designation and age.
  hr.age_wise_statement(p_as_of DATE) RETURNS TABLE (age_band TEXT, designation TEXT,
  employees INTEGER) with bands 'under 30','30-39','40-49','50-54','55-58','59+'.
  hr.movement_statement(p_from DATE, p_to DATE) RETURNS TABLE (employee_id, name,
  movement TEXT ('transfer' or 'promotion'), from_office, to_office, from_designation,
  to_designation, joined_on, order_no) for orders joined in the range.

Functional rules
- Manpower figures are always computed from postings and statuses, never typed.
- Employees can raise their own requests without HR permissions, and cannot decide them.
- Promotion eligibility and seniority are computed by one function so every report
  agrees.
- Nothing is deleted.

Edge cases
- Overlapping sanctioned rows for the same office/post/designation -> rejected.
- An employee on PRL in a sanctioned post -> the post shows as vacant.
- Transfer request to the employee's current office -> rejected.
- Second open request -> rejected.
- Stay request on a released order -> rejected on accept.
- Same-office promotion does not reset the long-stay count; a transfer does.
- Cycle in month 5 -> rejected; cycle from GM to DGM (junior) -> rejected.
- Candidate under withholding_promotion on eligibility_date -> excluded.
- Moving a cycle to board_done with more recommended than vacancies -> rejected.

Non-functional rules
- hr.v_manpower_position for 600 offices and 5,000 employees returns in under 1 s.
- hr.build_promotion_candidates over 5,000 employees finishes in under 2 s.

Acceptance criteria (run as rakub_app; tests build their own data inside
BEGIN ... ROLLBACK; app.user_id switches between HR, checker and employee users)
t71_sanctioned       Overlapping sanctioned rows fail; a branch with 2 sanctioned
                     managers, 1 substantive holder, 1 officiating and 1 on PRL shows
                     filled 1, officiating 1, vacancy 1.
t72_vacancies        v_vacancies lists only rows with vacancy > 0; a surplus row
                     shows a negative vacancy in v_manpower_position.
t73_transfer_request An employee_self_service user creates their own request
                     without transfers permission; cannot create one for another
                     employee; can withdraw it; a second open request fails; a request
                     to the current office fails; the submitter cannot accept it.
t74_stay_request     Accepting a stay request on an issued order makes the order
                     'stayed'; on a released order it fails.
t75_long_stay        An employee posted at one office from 2022-01-01 with a
                     same-office promotion on 2024-01-01 appears on 2025-06-01 with
                     stay_since 2022-01-01 and '3 yrs 5 mo'; an employee transferred
                     in 2024 does not.
t76_promotion_cycle  Month 5 fails; a junior target fails; build_promotion_candidates
                     includes the eligible employee and excludes suspended, punished
                     (withholding_promotion) and short-service employees; running it
                     again adds 0; too many recommended blocks board_done.
t77_seniority        Ranks follow designation_since, then joining_date, then
                     date_of_birth, then employee_no.
t78_info_sheet       v_promotion_information_sheet shows highest education and home
                     district for a candidate.
t79_statements       age_wise_statement puts a 56-year-old in '55-58';
                     movement_statement returns one transfer and one promotion joined
                     in the range and nothing outside it.
Each test prints 'OK tNN_name' when it passes and raises an error naming the test
when it fails.

Assumptions
- Steps 01-08 are applied and tests t01-t70 pass.
- ACR scores for promotion boards are added in step 10.
- RAKUB supplies the real sanctioned-post figures (organogram) later as data.

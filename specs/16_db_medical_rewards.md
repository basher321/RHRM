# 16 - Medical claims (M12) and achievements / rewards (M13)

Purpose
Handle medical aid and hospitalisation claims with rule-based eligibility by pay
grade, automatic calculation, checking, approval and payment record; and record
special achievements and rewards in the employee's history and service book.

Scope
Exactly these files:
1. db/migrations/016_medical_rewards.sql - everything in Contract; ends with
   SELECT hr.assert_rls_conventions().
2. db/seed/016_medical.sql - provisional claim types and provisional eligibility
   rules (one rule per claim type covering grades 1-20), number sequence
   medical_claim_no (prefix 'MED-', pad 6). Safe to run twice.
3. db/seed/sample/116_sample_medical_rewards.sql - SAMPLE claims in several statuses
   and a few achievements and rewards. Safe to run twice.
4. db/tests/t134..t141 - one file per acceptance criterion.
Nothing else.

Contract
All tables: uuid id PK, created_at, updated_at, standard triggers, default privileges
(no DELETE), RLS per CLAUDE.md. Resources: medical_claims, rewards. Money in poisha,
rates in bps, integer arithmetic only.

A. Claim types (master; readable by all signed-in roles; writes need medical_claims 'edit')
  hr.medical_claim_types: claim_type_code TEXT UNIQUE, name_en TEXT NOT NULL,
  name_bn TEXT NULL, description TEXT NULL, needs_hospital BOOLEAN NOT NULL DEFAULT false,
  is_provisional BOOLEAN NOT NULL DEFAULT true, is_active, sort_order.
  Seed: outdoor_treatment, hospitalisation (needs_hospital), surgery (needs_hospital),
  maternity_delivery (needs_hospital), medicine, spectacles, dental, other.

B. Eligibility rules (resource medical_claims)
  hr.medical_eligibility_rules: claim_type_id NOT NULL,
  grade_from SMALLINT NOT NULL, grade_to SMALLINT NOT NULL,
  CHECK (1 <= grade_from AND grade_from <= grade_to AND grade_to <= 20),
  covers TEXT NOT NULL CHECK (covers IN ('self','family','both')),
  reimburse_bps INTEGER NOT NULL CHECK (reimburse_bps BETWEEN 1 AND 10000),
  max_per_claim_poisha BIGINT NULL CHECK (> 0), max_per_year_poisha BIGINT NULL CHECK (> 0),
  max_claims_per_year SMALLINT NULL CHECK (> 0),
  min_service_months SMALLINT NOT NULL DEFAULT 0,
  effective_from DATE NOT NULL, effective_to DATE NULL, remarks TEXT NULL.
  EXCLUDE: for the same claim_type_id, grade ranges (int4range inclusive) and date
  ranges never both overlap.
  Seed (provisional, effective 2000-01-01, grades 1-20): covers 'both',
  reimburse_bps 10000, max_per_claim 50,000 taka for hospitalisation and surgery,
  10,000 taka for the others, max_per_year 1,00,000 taka, no claim count limit.
  hr.medical_rule_for(p_employee_id uuid, p_claim_type_id uuid, p_date DATE) RETURNS
  hr.medical_eligibility_rules - by the employee's grade_no from hr.pay_on on p_date;
  NULL when none.

C. Claims (resource medical_claims)
  hr.medical_claims: claim_no TEXT UNIQUE NOT NULL (from hr.next_number('medical_claim_no')
  when empty), employee_id NOT NULL, claim_type_id NOT NULL,
  patient_kind TEXT NOT NULL CHECK (patient_kind IN ('self','spouse','child','parent','other')),
  patient_name TEXT NOT NULL, treatment_from DATE NOT NULL, treatment_to DATE NOT NULL,
  hospital_name TEXT NULL, diagnosis_text TEXT NULL,
  fiscal_year SMALLINT NOT NULL (set by trigger = hr.fiscal_year_of(treatment_from)),
  claimed_amount_poisha BIGINT NOT NULL CHECK (> 0),
  eligible_amount_poisha BIGINT NULL, calc_note TEXT NULL,
  passed_amount_poisha BIGINT NULL, deduction_reason TEXT NULL,
  status TEXT NOT NULL DEFAULT 'submitted' CHECK (status IN ('submitted','checked',
     'approved','rejected','paid','withdrawn')),
  submitted_by uuid NOT NULL DEFAULT hr.current_user_id(), checked_by uuid NULL,
  checked_at timestamptz NULL, approved_by uuid NULL, approved_at timestamptz NULL,
  reject_reason TEXT NULL, paid_on DATE NULL,
  paid_via TEXT NULL CHECK (paid_via IN ('payroll','bank','cash')), payment_ref TEXT NULL.
  CHECKs: treatment_to >= treatment_from; treatment_from <= current_date;
  rejected needs reject_reason; paid needs paid_on and paid_via;
  passed_amount_poisha <= eligible_amount_poisha when both set;
  passed < eligible needs deduction_reason.
  Trigger on submit: needs_hospital types need hospital_name.
  hr.medical_claim_documents: claim_id NOT NULL, document_id NOT NULL -> hr.documents,
  UNIQUE (claim_id, document_id).
  Transitions: submitted->checked, submitted->rejected, submitted->withdrawn,
  checked->approved, checked->rejected, approved->paid. rejected, paid and withdrawn
  never change.
  hr.calculate_medical_claim(p_claim_id uuid) RETURNS BIGINT - called on
  submitted->checked (and callable while submitted for a preview). Uses
  hr.medical_rule_for on treatment_from. Errors (clear text) when: no rule;
  service months since joining_date < min_service_months; patient_kind 'self' with
  covers 'family', or a family patient_kind with covers 'self'; approved + paid claims
  of this type in the fiscal year already reach max_claims_per_year.
  eligible = claimed x reimburse_bps / 10000 (rounded down), then capped by
  max_per_claim_poisha, then by max_per_year_poisha minus approved + paid amounts of
  the same employee and type in the fiscal year (never below 0). Writes
  eligible_amount_poisha and a calc_note listing each cap applied.
  Checking needs medical_claims 'edit' and a user other than submitted_by;
  approving needs 'approve' and a user other than submitted_by and checked_by;
  passed_amount_poisha defaults to eligible_amount_poisha on approval.
  Withdraw only by the employee's own user or submitted_by.

D. Achievements and rewards (resource rewards)
  hr.achievements: employee_id NOT NULL, achievement_kind TEXT NOT NULL CHECK
  (achievement_kind IN ('special_achievement','reward')),
  subject TEXT NOT NULL, details TEXT NULL, achievement_date DATE NOT NULL,
  office_id uuid NOT NULL (posting office on achievement_date, set by trigger),
  reward_amount_poisha BIGINT NULL CHECK (> 0), order_no TEXT NULL, order_date DATE NULL,
  document_id uuid NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','issued','cancelled')),
  created_by uuid NOT NULL DEFAULT hr.current_user_id(), issued_by uuid NULL, issued_at timestamptz NULL.
  Transitions draft->issued (rewards 'approve', not created_by), draft->cancelled.
  issued and cancelled never change. reward_amount_poisha only for kind 'reward'.
  CREATE OR REPLACE hr.v_service_book (and hr.service_book): add event_kind
  'achievement' rows for issued achievements ('Reward: <subject>', with amount when
  present). All other rows and columns unchanged.

E. Views (security_invoker)
  hr.v_medical_claim_register: claim_no, employee, office, type, patient, dates,
  fiscal_year, claimed, eligible, passed, status (amounts also as taka text).
  hr.v_medical_claims_by_year: per employee, type and fiscal year: number of claims and
  totals claimed / passed (approved + paid only).
  hr.v_achievements: issued achievements with employee, office, kind, subject, date,
  amount.

F. Access
  Claims and claim documents: SELECT when (medical_claims 'view' and
  can_see_employee) or own claims; an employee may submit and withdraw own claims
  without permissions; check / approve / pay per C. A user who can see the employee
  but lacks medical_claims 'view' sees no claim rows.
  Rules: readable with medical_claims 'view'; writes need 'edit'.
  Achievements: SELECT when (rewards 'view' and can_see_employee) or own issued rows;
  writes need rewards permissions.

Functional rules
- The eligible amount is always computed by one function from the rule valid for the
  employee's grade on the treatment date.
- Submitter, checker and approver of a claim are three different users.
- The yearly cap counts only approved and paid claims of the same fiscal year.
- Medical details are visible only to medical-claims users and the employee.
- Nothing is deleted.

Edge cases
- Overlapping rules for the same type, grades and dates -> rejected.
- Claimed Tk 50,000 at 80% (8000 bps) with no caps -> eligible Tk 40,000.
- Same with max_per_claim Tk 30,000 -> Tk 30,000.
- max_per_year Tk 40,000 with Tk 20,000 already approved this fiscal year -> Tk 20,000.
- Already at the yearly cap -> eligible 0 (allowed; approver may reject).
- No rule for the employee's grade -> clear error at check.
- Spouse claim under a 'self' rule -> rejected.
- Treatment in the future -> rejected.
- Hospitalisation without hospital_name -> rejected.
- Passed above eligible -> rejected; passed below eligible without reason -> rejected.
- The checker approving the same claim -> rejected.

Non-functional rules
- hr.calculate_medical_claim runs in under 50 ms.

Acceptance criteria (run as rakub_app; tests build their own data inside
BEGIN ... ROLLBACK; app.user_id switches between employee, checker and approver)
t134_rules         Overlapping rules fail; medical_rule_for picks the rule for the
                   grade held on the treatment date (before and after a promotion).
t135_calculation   The three amount cases above give 4000000, 3000000 and 2000000
                   poisha; a capped-out employee gets 0 with a calc_note naming the cap.
t136_claim_rules   No rule, a spouse under a 'self' rule, short service, a future
                   treatment date and hospitalisation without hospital each fail.
t137_workflow      The submitter cannot check; the checker cannot approve; a third
                   user approves; passed above eligible fails; below without reason
                   fails; 'paid' without paid_on fails; a paid claim cannot change.
t138_privacy       A user who sees the employee but lacks medical_claims 'view' sees
                   no claims; a self-service user sees own claims only and can
                   submit and withdraw.
t139_achievement   The maker cannot issue; a checker issues; reward_amount on a
                   special_achievement fails; an issued row cannot change.
t140_service_book  An issued reward appears in hr.service_book with its subject and
                   amount; a draft one does not.
t141_reports       v_medical_claims_by_year totals approved and paid claims only, per
                   fiscal year.
Each test prints 'OK tNN_name' when it passes and raises an error naming the test
when it fails.

Assumptions
- Steps 01-15 are applied and tests t01-t133 pass.
- RAKUB supplies its real claim types and eligibility rules; they replace the
  provisional seed as new rule rows.
- Paying approved claims or rewards through payroll is added in step 21.

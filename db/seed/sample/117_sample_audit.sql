-- 117_sample_audit.sql
-- SAMPLE audits, observations, show causes, responses and liabilities for development
-- only. sample_hr_maker records; sample_hr_checker classifies, issues and decides.
--   * Internal audit of Sherpur Branch (SMP-BR-01), received 2026-07-10:
--       para 1 open, with branch, controlling-authority and head-office responses;
--       para 2 part_3, closed with no objection;
--       para 3 part_2, show cause to SMP-E-019 issued, replied, decided satisfactory,
--              then settled.
--   * Special audit of Shibganj Branch (SMP-BR-02), received 2026-08-01:
--       para 1 part_1, SMP-E-021 (on PRL) listed with a Tk 50,000 liability (Tk 10,000
--              recovered); a charge sheet proposed (draft) -> charge_sheet_proposed.
--   * Bangladesh Bank audit of Sherpur Branch, received 2026-09-15:
--       para 1 open; para 2 part_3, closed with no objection on 2026-10-20.
--   * Commercial audit of Shibganj Branch, received 2026-10-05:
--       para 1 part_3 (classified), with department, compliance and meeting dates.
--   * A complaint from the Divisional Audit Office about Shibganj Branch, dropped.
-- Run as rakub_owner (db/tools/migrate.ps1 -Sample), after 101, 105 and the seeds
-- (db/seed/017_audit.sql).
-- Safe to run more than once: each audit is skipped when an audit with its auditor_text
-- exists; the complaint when a complaint with its title exists.

BEGIN;

DO $$
DECLARE
  v_maker   uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_maker');
  v_checker uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_checker');
  v_br1     uuid := (SELECT id FROM hr.offices WHERE office_code = 'SMP-BR-01');
  v_br2     uuid := (SELECT id FROM hr.offices WHERE office_code = 'SMP-BR-02');
  v_da      uuid := (SELECT id FROM hr.offices WHERE office_code = 'SMP-DA-01');
  v_div     uuid := (SELECT id FROM hr.offices WHERE office_code = 'SMP-DV-01');
  v_e019    uuid := (SELECT id FROM hr.employees WHERE employee_no = 'SMP-E-019');
  v_e021    uuid := (SELECT id FROM hr.employees WHERE employee_no = 'SMP-E-021');
  v_audit   uuid;
  v_obs     uuid;
  v_sc      uuid;
BEGIN
  IF v_maker IS NULL OR v_checker IS NULL OR v_br1 IS NULL OR v_br2 IS NULL OR v_da IS NULL OR v_div IS NULL
     OR v_e019 IS NULL OR v_e021 IS NULL THEN
    RAISE EXCEPTION '117_sample_audit: sample users, offices or employees are missing (run the seeds, 101 and 105 first)';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.number_sequences WHERE seq_key = 'audit_no') THEN
    RAISE EXCEPTION '117_sample_audit: the audit seed is missing (run db/seed/017_audit.sql first)';
  END IF;

  -- Internal audit ---------------------------------------------------------------------
  IF NOT EXISTS (SELECT 1 FROM hr.audits WHERE auditor_text = 'SAMPLE Internal Audit Team') THEN
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.audits (audit_kind, audited_office_id, auditor_office_id, auditor_text, period_from, period_to,
                           report_received_on, remarks)
    VALUES ('internal', v_br1, v_da, 'SAMPLE Internal Audit Team', '2026-01-01', '2026-06-30', '2026-07-10', 'SAMPLE')
    RETURNING id INTO v_audit;

    INSERT INTO hr.audit_observations (audit_id, source_kind, para_no, raised_by_kind, raised_by_office_id,
                                       concerned_office_id, title, description, irregularity_amount_poisha)
    VALUES (v_audit, 'audit_para', '1', 'div_audit_office', v_da, v_br1,
            'Cash register not balanced daily (Sample)', 'SAMPLE: cash register not balanced on 12 days', NULL)
    RETURNING id INTO v_obs;
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.observation_responses (observation_id, response_level, response_text, responded_on)
    VALUES (v_obs, 'branch', 'SAMPLE: register now balanced daily', '2026-07-25');
    PERFORM set_config('app.user_id', v_checker::text, true);
    INSERT INTO hr.observation_responses (observation_id, response_level, response_text, responded_on)
    VALUES (v_obs, 'controlling_authority', 'SAMPLE: verified by the zone', '2026-08-05'),
           (v_obs, 'head_office', 'SAMPLE: may be settled after next inspection', '2026-08-20');

    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.audit_observations (audit_id, source_kind, para_no, raised_by_kind, raised_by_office_id,
                                       concerned_office_id, title, description)
    VALUES (v_audit, 'audit_para', '2', 'div_audit_office', v_da, v_br1,
            'Signature card missing (Sample)', 'SAMPLE: one signature card missing')
    RETURNING id INTO v_obs;
    PERFORM set_config('app.user_id', v_checker::text, true);
    UPDATE hr.audit_observations SET status = 'classified', icc_part = 'part_3' WHERE id = v_obs;
    PERFORM set_config('app.user_id', v_maker::text, true);
    UPDATE hr.audit_observations SET status = 'closed_no_objection', settled_on = '2026-08-01' WHERE id = v_obs;

    INSERT INTO hr.audit_observations (audit_id, source_kind, para_no, raised_by_kind, raised_by_office_id,
                                       concerned_office_id, title, description, irregularity_amount_poisha)
    VALUES (v_audit, 'audit_para', '3', 'div_audit_office', v_da, v_br1,
            'Loan disbursed before documents (Sample)', 'SAMPLE: crop loan disbursed before documents', 15000000)
    RETURNING id INTO v_obs;
    PERFORM set_config('app.user_id', v_checker::text, true);
    UPDATE hr.audit_observations SET status = 'classified', icc_part = 'part_2' WHERE id = v_obs;
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.show_causes (observation_id, to_employee_id, subject, details)
    VALUES (v_obs, v_e019, 'Loan disbursed before documents (Sample)', 'SAMPLE: explain within 15 days')
    RETURNING id INTO v_sc;
    PERFORM set_config('app.user_id', v_checker::text, true);
    UPDATE hr.show_causes SET status = 'issued', issue_date = '2026-07-20', reply_due_date = '2026-08-04' WHERE id = v_sc;
    UPDATE hr.show_causes SET status = 'replied', reply_text = 'SAMPLE: documents were collected the next day',
                              reply_received_on = '2026-08-02'
     WHERE id = v_sc;
    UPDATE hr.show_causes SET status = 'decided', decision = 'satisfactory', decision_note = 'SAMPLE: accepted'
     WHERE id = v_sc;
    PERFORM set_config('app.user_id', v_maker::text, true);
    UPDATE hr.audit_observations SET status = 'settled', settled_on = '2026-08-10',
                                     settlement_note = 'SAMPLE: explanation accepted'
     WHERE id = v_obs;
  END IF;

  -- Special audit with a part_1 para and a liability ----------------------------------
  IF NOT EXISTS (SELECT 1 FROM hr.audits WHERE auditor_text = 'SAMPLE Special Audit Team') THEN
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.audits (audit_kind, audited_office_id, auditor_text, period_from, period_to,
                           report_received_on, remarks)
    VALUES ('special', v_br2, 'SAMPLE Special Audit Team', '2025-07-01', '2026-06-30', '2026-08-01', 'SAMPLE')
    RETURNING id INTO v_audit;
    INSERT INTO hr.audit_observations (audit_id, source_kind, para_no, raised_by_kind, raised_by_office_id,
                                       concerned_office_id, title, description, irregularity_amount_poisha)
    VALUES (v_audit, 'audit_para', '1', 'icc', v_div, v_br2,
            'Fake loan file (Sample)', 'SAMPLE: loan sanctioned against a fake title deed', 5000000)
    RETURNING id INTO v_obs;
    INSERT INTO hr.observation_persons (observation_id, employee_id, person_role, liability_amount_poisha,
                                        liability_recovered_poisha, remarks)
    VALUES (v_obs, v_e021, 'responsible', 5000000, 1000000, 'SAMPLE');
    PERFORM set_config('app.user_id', v_checker::text, true);
    UPDATE hr.audit_observations SET status = 'classified', icc_part = 'part_1' WHERE id = v_obs;
    PERFORM set_config('app.user_id', v_maker::text, true);
    PERFORM hr.propose_charge_sheet_from_observation(v_obs, v_e021, 'SAMPLE: sanctioned a loan against a fake title deed');
  END IF;

  -- Bangladesh Bank audit --------------------------------------------------------------
  IF NOT EXISTS (SELECT 1 FROM hr.audits WHERE auditor_text = 'SAMPLE Bangladesh Bank Team') THEN
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.audits (audit_kind, audited_office_id, auditor_text, period_from, period_to,
                           report_received_on, remarks)
    VALUES ('bangladesh_bank', v_br1, 'SAMPLE Bangladesh Bank Team', '2025-07-01', '2026-06-30', '2026-09-15', 'SAMPLE')
    RETURNING id INTO v_audit;
    INSERT INTO hr.audit_observations (audit_id, source_kind, para_no, raised_by_kind, raised_by_office_id,
                                       concerned_office_id, title, description)
    VALUES (v_audit, 'audit_para', '1', 'other', v_div, v_br1, 'KYC forms incomplete (Sample)', 'SAMPLE: 8 KYC forms incomplete');
    INSERT INTO hr.audit_observations (audit_id, source_kind, para_no, raised_by_kind, raised_by_office_id,
                                       concerned_office_id, title, description)
    VALUES (v_audit, 'audit_para', '2', 'other', v_div, v_br1, 'Interest wrongly charged (Sample)', 'SAMPLE: interest charged twice')
    RETURNING id INTO v_obs;
    PERFORM set_config('app.user_id', v_checker::text, true);
    UPDATE hr.audit_observations SET status = 'classified', icc_part = 'part_3' WHERE id = v_obs;
    PERFORM set_config('app.user_id', v_maker::text, true);
    UPDATE hr.audit_observations SET status = 'closed_no_objection', settled_on = '2026-10-20' WHERE id = v_obs;
  END IF;

  -- Commercial audit -------------------------------------------------------------------
  IF NOT EXISTS (SELECT 1 FROM hr.audits WHERE auditor_text = 'SAMPLE Commercial Audit Directorate') THEN
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.audits (audit_kind, audited_office_id, auditor_text, period_from, period_to,
                           report_received_on, remarks)
    VALUES ('commercial', v_br2, 'SAMPLE Commercial Audit Directorate', '2024-07-01', '2025-06-30', '2026-10-05', 'SAMPLE')
    RETURNING id INTO v_audit;
    INSERT INTO hr.audit_observations (audit_id, source_kind, para_no, raised_by_kind, raised_by_office_id,
                                       concerned_office_id, department_text, title, description,
                                       irregularity_amount_poisha, compliance_date, bilateral_meeting_on,
                                       trilateral_meeting_on)
    VALUES (v_audit, 'audit_para', '1', 'other', v_div, v_br2, 'Loans and Advances',
            'Penal interest not charged (Sample)', 'SAMPLE: penal interest not charged on overdue loans',
            2500000, '2026-10-25', '2026-11-05', '2026-11-15')
    RETURNING id INTO v_obs;
    PERFORM set_config('app.user_id', v_checker::text, true);
    UPDATE hr.audit_observations SET status = 'classified', icc_part = 'part_3' WHERE id = v_obs;
  END IF;

  -- Complaint, dropped -----------------------------------------------------------------
  IF NOT EXISTS (SELECT 1 FROM hr.audit_observations WHERE title = 'Rude behaviour with a client (Sample)') THEN
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.audit_observations (source_kind, raised_by_kind, raised_by_office_id, concerned_office_id,
                                       title, description)
    VALUES ('complaint', 'div_audit_office', v_da, v_br2, 'Rude behaviour with a client (Sample)',
            'SAMPLE: a client complained about behaviour at the counter')
    RETURNING id INTO v_obs;
    PERFORM set_config('app.user_id', v_checker::text, true);
    UPDATE hr.audit_observations SET status = 'dropped', settlement_note = 'SAMPLE: complaint withdrawn by the client'
     WHERE id = v_obs;
  END IF;
END
$$;

COMMIT;

-- 010_acr.sql
-- ACR starter data for specs/10 (migration 011_acr): 9 PROVISIONAL form templates (one
-- per category) with the same 25 standard items of 4 marks each (total 100 marks =
-- 10000), the 5 score bands and parameter acr_years_for_promotion = 5.
-- RAKUB's real forms are loaded later as new template versions; these are then
-- deactivated. Bengali item labels are left NULL.
-- Run as rakub_owner (db/tools/migrate.ps1 -Seed). Safe to run more than once.
-- Items use NOT EXISTS (not ON CONFLICT): the item lock trigger fires before conflict
-- detection and would reject a re-run once ACRs use a template.

BEGIN;

-- Templates -------------------------------------------------------------------------
INSERT INTO hr.acr_form_templates (template_code, category, version, name_en)
VALUES
  ('officer_ho_v1',               'officer_ho',               1, 'Provisional ACR form - Officer (Head Office)'),
  ('officer_field_zm_manager_v1', 'officer_field_zm_manager', 1, 'Provisional ACR form - Officer (Field: Zonal Manager / Branch Manager)'),
  ('officer_field_other_v1',      'officer_field_other',      1, 'Provisional ACR form - Officer (Field: other)'),
  ('officer_zao_v1',              'officer_zao',              1, 'Provisional ACR form - Officer (Zonal Audit Office)'),
  ('officer_audit_v1',            'officer_audit',            1, 'Provisional ACR form - Officer (Audit)'),
  ('officer_other_v1',            'officer_other',            1, 'Provisional ACR form - Officer (other)'),
  ('staff_ho_v1',                 'staff_ho',                 1, 'Provisional ACR form - Staff (Head Office)'),
  ('staff_field_v1',              'staff_field',              1, 'Provisional ACR form - Staff (Field)'),
  ('staff_other_v1',              'staff_other',              1, 'Provisional ACR form - Staff (other)')
ON CONFLICT (template_code) DO NOTHING;

-- Items: the same 25 items in every provisional template, 400 each ----------------------
INSERT INTO hr.acr_form_items (template_id, item_code, label_en, max_marks_x100, sort_order)
SELECT t.id, v.item_code, v.label_en, 400, v.sort_order
  FROM hr.acr_form_templates t
 CROSS JOIN (VALUES
    ( 1::smallint, 'discipline',             'Sense of discipline'),
    ( 2, 'judgement',              'Judgement and sense of proportion'),
    ( 3, 'intelligence',           'Intelligence and mental alertness'),
    ( 4, 'initiative',             'Initiative and drive'),
    ( 5, 'personality',            'Personality'),
    ( 6, 'cooperation',            'Cooperation'),
    ( 7, 'punctuality',            'Punctuality'),
    ( 8, 'reliability',            'Reliability'),
    ( 9, 'responsibility',         'Sense of responsibility'),
    (10, 'interest_in_work',       'Interest in work'),
    (11, 'promptness',             'Promptness in action'),
    (12, 'integrity',              'Integrity'),
    (13, 'professional_knowledge', 'Professional knowledge'),
    (14, 'quality_of_work',        'Quality of work'),
    (15, 'quantity_of_work',       'Quantity of work'),
    (16, 'decision_making',        'Ability to take decisions'),
    (17, 'implementation',         'Ability to implement decisions'),
    (18, 'supervision',            'Ability to supervise and guide'),
    (19, 'teamwork',               'Interest in teamwork'),
    (20, 'work_under_pressure',    'Ability to work under pressure'),
    (21, 'written_expression',     'Written expression'),
    (22, 'oral_expression',        'Oral expression'),
    (23, 'client_behaviour',       'Behaviour with clients and the public'),
    (24, 'commitment',             'Commitment to the bank''s objectives'),
    (25, 'rules_knowledge',        'Knowledge of rules and procedures')
 ) AS v (sort_order, item_code, label_en)
 WHERE t.template_code LIKE '%\_v1' AND t.is_provisional
   AND NOT EXISTS (SELECT 1 FROM hr.acr_form_items i
                    WHERE i.template_id = t.id AND i.item_code = v.item_code);

-- Score bands -------------------------------------------------------------------------
INSERT INTO hr.acr_score_bands (band_code, name_en, min_x100, max_x100, is_adverse)
SELECT v.band_code, v.name_en, v.min_x100, v.max_x100, v.is_adverse
  FROM (VALUES
    ('outstanding',   'Outstanding',   9500, 10000, false),
    ('very_good',     'Very good',     8500,  9499, false),
    ('good',          'Good',          6100,  8499, false),
    ('average',       'Average',       4100,  6099, false),
    ('below_average', 'Below average',    0,  4099, true)
  ) AS v (band_code, name_en, min_x100, max_x100, is_adverse)
 WHERE NOT EXISTS (SELECT 1 FROM hr.acr_score_bands b WHERE b.band_code = v.band_code);

-- Parameter ---------------------------------------------------------------------------
INSERT INTO hr.system_parameters
  (param_key, category, value_type, param_value, effective_from, description_en)
VALUES
  ('acr_years_for_promotion', 'functional', 'integer', '5', '2000-01-01',
   'Number of calendar years of final ACRs averaged for promotion')
ON CONFLICT DO NOTHING;

COMMIT;

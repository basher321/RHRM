-- 038_design_defaults.sql  (design conformance seed)
-- Values the design's forms do not ask for: the Employee ID sequence (the design assigns
-- the Employee ID on save) and the file post code used in the personal file number when
-- none is given. Run as rakub_owner. Safe to run twice.

BEGIN;

-- The sequence starts after the highest numeric Employee ID already in use.
INSERT INTO hr.number_sequences (seq_key, prefix, next_value, pad_width, description_en)
SELECT 'employee_no', '',
       coalesce((SELECT max(employee_no::bigint) FROM hr.employees WHERE employee_no ~ '^[0-9]{1,15}$'), 0) + 1,
       6, 'Employee ID (assigned on save)'
ON CONFLICT (seq_key) DO NOTHING;

INSERT INTO hr.system_parameters (param_key, category, value_type, param_value, effective_from, description_en)
VALUES ('default_file_post_code', 'functional', 'text', '0000', '2000-01-01',
        'File post code used in the personal file number when the Employee Register form gives none')
ON CONFLICT DO NOTHING;

COMMIT;

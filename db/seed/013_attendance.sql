-- 013_attendance.sql
-- Parameters, shifts and fixed-date holidays for spec 13 (migration 014_attendance).
-- Run as rakub_owner (db/tools/migrate.ps1 -Seed). Safe to run more than once.
--
-- Shift 'ramadan' is provisional (CONFIRM WITH RAKUB).
-- Holidays: fixed-date holidays for 2026 and 2027 only, for every office. Left out:
--   * National Mourning Day (15 Aug): not confirmed as a public holiday in the 2026 and
--     2027 government lists (the spec says leave it out if unsure);
--   * any other fixed-date holiday added to the government list (e.g. 5 Aug) and every
--     moon-dependent holiday (Eid, Shab-e-Barat, Ashura, Durga Puja, ...): HR enters them.
-- name_bn is left NULL.

BEGIN;

INSERT INTO hr.system_parameters
  (param_key, category, value_type, param_value, effective_from, description_en)
VALUES
  ('weekly_off_days', 'functional', 'text', 'fri,sat', '2000-01-01',
   'Weekly off days, comma-separated three-letter English day names'),
  ('overtime_after_minutes', 'functional', 'integer', '30', '2000-01-01',
   'Minutes after shift end before overtime counts'),
  ('gps_radius_m', 'functional', 'integer', '300', '2000-01-01',
   'Largest distance in metres between a mobile GPS punch and the posted office'),
  ('attendance_min_minutes_half_day', 'functional', 'integer', '240', '2000-01-01',
   'Worked minutes below which a day with in and out punches is a half day')
ON CONFLICT DO NOTHING;

INSERT INTO hr.shifts (shift_code, name_en, start_time, end_time, late_grace_minutes, early_grace_minutes,
                       is_provisional, sort_order)
VALUES
  ('general', 'General', '09:00', '17:00', 15, 0, false, 10),
  ('ramadan', 'Ramadan', '09:00', '15:30', 15, 0, true,  20)
ON CONFLICT (shift_code) DO NOTHING;

INSERT INTO hr.holidays (holiday_date, name_en, holiday_kind, office_id)
SELECT v.holiday_date, v.name_en, v.holiday_kind, NULL
  FROM (VALUES
    (DATE '2026-02-21', 'International Mother Language Day', 'public'),
    (DATE '2026-03-26', 'Independence Day',                  'public'),
    (DATE '2026-04-14', 'Bengali New Year',                  'public'),
    (DATE '2026-05-01', 'May Day',                           'public'),
    (DATE '2026-07-01', 'Bank Holiday',                      'bank'),
    (DATE '2026-12-16', 'Victory Day',                       'public'),
    (DATE '2026-12-25', 'Christmas Day',                     'public'),
    (DATE '2026-12-31', 'Bank Holiday',                      'bank'),
    (DATE '2027-02-21', 'International Mother Language Day', 'public'),
    (DATE '2027-03-26', 'Independence Day',                  'public'),
    (DATE '2027-04-14', 'Bengali New Year',                  'public'),
    (DATE '2027-05-01', 'May Day',                           'public'),
    (DATE '2027-07-01', 'Bank Holiday',                      'bank'),
    (DATE '2027-12-16', 'Victory Day',                       'public'),
    (DATE '2027-12-25', 'Christmas Day',                     'public'),
    (DATE '2027-12-31', 'Bank Holiday',                      'bank')
  ) AS v (holiday_date, name_en, holiday_kind)
 WHERE NOT EXISTS (SELECT 1 FROM hr.holidays h
                    WHERE h.holiday_date = v.holiday_date AND h.office_id IS NULL);

COMMIT;

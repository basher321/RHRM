-- 037_company_profile.sql  (specs/911_gap_11.md, Contract A seed)
-- The company profile row with the design defaults (CO_DEF in HRMS_TECHNICAL.html); the
-- English / Bengali name and the address come from the org_* parameters when they are set.
-- Run as rakub_owner. Safe to run twice: an existing row is never changed.

BEGIN;

INSERT INTO hr.company_profile
  (id, name_en, name_bn, short_name, description_line, dept_line, address, phone, email, website,
   signin_headline, signin_intro, signin_slogan, watermark)
SELECT 1,
       coalesce(nullif((SELECT param_value FROM hr.system_parameters
                         WHERE param_key = 'org_name_en' AND office_id IS NULL
                         ORDER BY effective_from DESC LIMIT 1), ''), 'Rajshahi Krishi Unnayan Bank'),
       coalesce(nullif((SELECT param_value FROM hr.system_parameters
                         WHERE param_key = 'org_name_bn' AND office_id IS NULL
                         ORDER BY effective_from DESC LIMIT 1), ''), 'রাজশাহী কৃষি উন্নয়ন ব্যাংক'),
       'RAKUB',
       'উত্তর-পশ্চিমাঞ্চলে রাষ্ট্রীয় মালিকানাধীন একটি বিশেষায়িত ব্যাংক',
       'Human Resources Division, Head Office',
       nullif((SELECT param_value FROM hr.system_parameters
                WHERE param_key = 'org_address_en' AND office_id IS NULL
                ORDER BY effective_from DESC LIMIT 1), ''),
       '+8802-XXXXXXX',
       NULL,
       NULL,
       'Smart People • Smart Management • A Stronger Bank',
       'A modern HR Payroll system for efficient employee management, attendance tracking and payroll processing.',
       'সেবা, উন্নয়ন ও সমৃদ্ধির পথে...',
       true
ON CONFLICT (id) DO NOTHING;

COMMIT;

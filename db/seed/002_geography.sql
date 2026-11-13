-- 002_geography.sql
-- The 8 administrative divisions and 64 districts of Bangladesh (no thanas).
-- Codes use the Bangladesh Bureau of Statistics (BBS) geocodes:
--   divisions 'DV-<2-digit BBS code>', districts 'DS-<2-digit BBS code>'.
-- Run as rakub_owner (db/tools/migrate.ps1 -Seed). Safe to run more than once.
-- UTF-8 without a byte-order mark.

BEGIN;

INSERT INTO hr.geo_divisions (code, name_en, name_bn)
VALUES
  ('DV-10', 'Barishal',   'বরিশাল'),
  ('DV-20', 'Chattogram', 'চট্টগ্রাম'),
  ('DV-30', 'Dhaka',      'ঢাকা'),
  ('DV-40', 'Khulna',     'খুলনা'),
  ('DV-45', 'Mymensingh', 'ময়মনসিংহ'),
  ('DV-50', 'Rajshahi',   'রাজশাহী'),
  ('DV-55', 'Rangpur',    'রংপুর'),
  ('DV-60', 'Sylhet',     'সিলেট')
ON CONFLICT DO NOTHING;

INSERT INTO hr.geo_districts (geo_division_id, code, name_en, name_bn)
SELECT dv.id, v.code, v.name_en, v.name_bn
  FROM (VALUES
    -- Barishal division (6)
    ('DV-10', 'DS-04', 'Barguna',         'বরগুনা'),
    ('DV-10', 'DS-06', 'Barishal',        'বরিশাল'),
    ('DV-10', 'DS-09', 'Bhola',           'ভোলা'),
    ('DV-10', 'DS-42', 'Jhalokati',       'ঝালকাঠি'),
    ('DV-10', 'DS-78', 'Patuakhali',      'পটুয়াখালী'),
    ('DV-10', 'DS-79', 'Pirojpur',        'পিরোজপুর'),
    -- Chattogram division (11)
    ('DV-20', 'DS-03', 'Bandarban',       'বান্দরবান'),
    ('DV-20', 'DS-12', 'Brahmanbaria',    'ব্রাহ্মণবাড়িয়া'),
    ('DV-20', 'DS-13', 'Chandpur',        'চাঁদপুর'),
    ('DV-20', 'DS-15', 'Chattogram',      'চট্টগ্রাম'),
    ('DV-20', 'DS-19', 'Cumilla',         'কুমিল্লা'),
    ('DV-20', 'DS-22', 'Cox''s Bazar',    'কক্সবাজার'),
    ('DV-20', 'DS-30', 'Feni',            'ফেনী'),
    ('DV-20', 'DS-46', 'Khagrachhari',    'খাগড়াছড়ি'),
    ('DV-20', 'DS-51', 'Lakshmipur',      'লক্ষ্মীপুর'),
    ('DV-20', 'DS-75', 'Noakhali',        'নোয়াখালী'),
    ('DV-20', 'DS-84', 'Rangamati',       'রাঙ্গামাটি'),
    -- Dhaka division (13)
    ('DV-30', 'DS-26', 'Dhaka',           'ঢাকা'),
    ('DV-30', 'DS-29', 'Faridpur',        'ফরিদপুর'),
    ('DV-30', 'DS-33', 'Gazipur',         'গাজীপুর'),
    ('DV-30', 'DS-35', 'Gopalganj',       'গোপালগঞ্জ'),
    ('DV-30', 'DS-48', 'Kishoreganj',     'কিশোরগঞ্জ'),
    ('DV-30', 'DS-54', 'Madaripur',       'মাদারীপুর'),
    ('DV-30', 'DS-56', 'Manikganj',       'মানিকগঞ্জ'),
    ('DV-30', 'DS-59', 'Munshiganj',      'মুন্সিগঞ্জ'),
    ('DV-30', 'DS-67', 'Narayanganj',     'নারায়ণগঞ্জ'),
    ('DV-30', 'DS-68', 'Narsingdi',       'নরসিংদী'),
    ('DV-30', 'DS-82', 'Rajbari',         'রাজবাড়ী'),
    ('DV-30', 'DS-86', 'Shariatpur',      'শরীয়তপুর'),
    ('DV-30', 'DS-93', 'Tangail',         'টাঙ্গাইল'),
    -- Khulna division (10)
    ('DV-40', 'DS-01', 'Bagerhat',        'বাগেরহাট'),
    ('DV-40', 'DS-18', 'Chuadanga',       'চুয়াডাঙ্গা'),
    ('DV-40', 'DS-41', 'Jashore',         'যশোর'),
    ('DV-40', 'DS-44', 'Jhenaidah',       'ঝিনাইদহ'),
    ('DV-40', 'DS-47', 'Khulna',          'খুলনা'),
    ('DV-40', 'DS-50', 'Kushtia',         'কুষ্টিয়া'),
    ('DV-40', 'DS-55', 'Magura',          'মাগুরা'),
    ('DV-40', 'DS-57', 'Meherpur',        'মেহেরপুর'),
    ('DV-40', 'DS-65', 'Narail',          'নড়াইল'),
    ('DV-40', 'DS-87', 'Satkhira',        'সাতক্ষীরা'),
    -- Mymensingh division (4)
    ('DV-45', 'DS-39', 'Jamalpur',        'জামালপুর'),
    ('DV-45', 'DS-61', 'Mymensingh',      'ময়মনসিংহ'),
    ('DV-45', 'DS-72', 'Netrokona',       'নেত্রকোণা'),
    ('DV-45', 'DS-89', 'Sherpur',         'শেরপুর'),
    -- Rajshahi division (8)
    ('DV-50', 'DS-10', 'Bogura',          'বগুড়া'),
    ('DV-50', 'DS-38', 'Joypurhat',       'জয়পুরহাট'),
    ('DV-50', 'DS-64', 'Naogaon',         'নওগাঁ'),
    ('DV-50', 'DS-69', 'Natore',          'নাটোর'),
    ('DV-50', 'DS-70', 'Chapainawabganj', 'চাঁপাইনবাবগঞ্জ'),
    ('DV-50', 'DS-76', 'Pabna',           'পাবনা'),
    ('DV-50', 'DS-81', 'Rajshahi',        'রাজশাহী'),
    ('DV-50', 'DS-88', 'Sirajganj',       'সিরাজগঞ্জ'),
    -- Rangpur division (8)
    ('DV-55', 'DS-27', 'Dinajpur',        'দিনাজপুর'),
    ('DV-55', 'DS-32', 'Gaibandha',       'গাইবান্ধা'),
    ('DV-55', 'DS-49', 'Kurigram',        'কুড়িগ্রাম'),
    ('DV-55', 'DS-52', 'Lalmonirhat',     'লালমনিরহাট'),
    ('DV-55', 'DS-73', 'Nilphamari',      'নীলফামারী'),
    ('DV-55', 'DS-77', 'Panchagarh',      'পঞ্চগড়'),
    ('DV-55', 'DS-85', 'Rangpur',         'রংপুর'),
    ('DV-55', 'DS-94', 'Thakurgaon',      'ঠাকুরগাঁও'),
    -- Sylhet division (4)
    ('DV-60', 'DS-36', 'Habiganj',        'হবিগঞ্জ'),
    ('DV-60', 'DS-58', 'Moulvibazar',     'মৌলভীবাজার'),
    ('DV-60', 'DS-90', 'Sunamganj',       'সুনামগঞ্জ'),
    ('DV-60', 'DS-91', 'Sylhet',          'সিলেট')
  ) AS v (division_code, code, name_en, name_bn)
  JOIN hr.geo_divisions dv ON dv.code = v.division_code
ON CONFLICT DO NOTHING;

COMMIT;

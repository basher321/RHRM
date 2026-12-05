// The employee record as GET /api/v1/employees/{id} returns it (spec 33).

export interface EmpName {
  name_en: string;
  name_bn: string | null;
  father_name_en: string;
  mother_name_en: string;
  spouse_name_en: string | null;
  first_name_en?: string | null;
  middle_name_en?: string | null;
  last_name_en?: string | null;
  effective_from: string;
}

export interface EmpAddress {
  line_en: string;
  post_office: string | null;
  post_code: string | null;
  geo_district_id: string;
  district_name_en: string | null;
  thana_name_en: string | null;
  thana_text?: string | null;
  village?: string | null;
  house_no?: string | null;
  road_block?: string | null;
  union_ward?: string | null;
}

export interface EmpRecord {
  id: string;
  version: string;
  employee_no: string;
  personal_file_no: string;
  file_post_code: string;
  date_of_birth: string | null;
  dob_source: string | null;
  gender: string | null;
  religion_id: string | null;
  religion_name_en: string | null;
  blood_group: string | null;
  marital_status: string | null;
  home_district_id: string | null;
  home_district_name_en: string | null;
  nationality: string | null;
  nid_last4: string | null;
  etin_last4: string | null;
  email: string | null;
  mobile: string | null;
  emergency_mobile: string | null;
  languages: string[] | null;
  joining_date: string | null;
  appointed_office_name_en: string | null;
  confirmation_date: string | null;
  prl_start_date: string | null;
  retirement_date: string | null;
  photo_document_id: string | null;
  signature_document_id: string | null;
  name: EmpName | null;
  addresses: { permanent?: EmpAddress; mailing?: EmpAddress; other?: EmpAddress } | null;
  posting: {
    office_name_en: string;
    designation_short_name: string;
    designation_name_en: string;
    grade_no: number | null;
    post_name_en: string;
    effective_from: string;
  } | null;
  status: { code: string; name_en: string } | null;
  class: { code: string; name_en: string } | null;
  quotas: { id: string; quota_type_id: string; name_en: string; certificate_no: string | null }[];
}

export const GENDERS: [string, string][] = [
  ["male", "Male"],
  ["female", "Female"],
  ["third_gender", "Third gender"],
];
export const DOB_SOURCES: [string, string][] = [
  ["ssc", "SSC certificate"],
  ["class_viii", "Class VIII certificate"],
  ["nid", "NID"],
];
export const BLOOD = ["A+", "A-", "B+", "B-", "AB+", "AB-", "O+", "O-"];
export const MARITAL: [string, string][] = [
  ["single", "Single"],
  ["married", "Married"],
  ["widowed", "Widowed"],
  ["divorced", "Divorced"],
  ["separated", "Separated"],
];

export const label = (pairs: [string, string][], v: string | null | undefined) =>
  pairs.find(([k]) => k === v)?.[1] ?? v ?? "";

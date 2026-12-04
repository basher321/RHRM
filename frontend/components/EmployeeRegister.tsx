"use client";

// Employee Register (design item emp.emp): the generic register with the employee's own
// New (joining an issued appointment), Profile and Edit drawers.

import { useState } from "react";
import { fmtD } from "@/lib/format";
import { EmployeeForm } from "./employee/EmployeeForm";
import { EmployeeProfile } from "./employee/EmployeeProfile";
import { GENDERS } from "./employee/types";
import { Register, type RegisterDef, type Row } from "./Register";

function ProfileThenEdit({ id, close, saved }: { id: string; close: () => void; saved: () => void }) {
  const [edit, setEdit] = useState(false);
  return edit ? (
    <EmployeeForm row={{ id }} onClose={close} onSaved={saved} />
  ) : (
    <EmployeeProfile id={id} onClose={close} onEdit={() => setEdit(true)} />
  );
}

const DEF: RegisterDef = {
  key: "emp.emp",
  title: "Employee Register",
  sub: "",
  designSub: "Includes Bengali and English names, quota, designation and post lists.",
  url: "/api/v1/employees",
  resource: "employee_records",
  search: "Search name, Bengali name, employee ID, file no. or NID last 4 (* and ? are wildcards)",
  cols: [
    { t: "Employee ID", k: "employee_no", sort: "employee_no" },
    { t: "Name (English)", k: "name_en", sort: "name" },
    { t: "Designation", k: "designation_short_name" },
    { t: "Employee Class", k: "class_name_en" },
    { t: "Place of Posting", k: "office_name_en" },
    { t: "Date of Joining", k: "joining_date", sort: "joining_date", fmt: (r: Row) => fmtD(r.joining_date as string | null) },
  ],
  statusTitle: "Employee Status",
  status: (r) => String(r.status_name_en ?? ""),
  editable: () => true,
  viewLabel: "Profile",
  conds: [
    { t: "Place of Posting", f: "office", type: "uuid", lookup: "offices" },
    { t: "Designation", f: "designation", type: "uuid", lookup: "designations" },
    { t: "Post", f: "post", type: "uuid", lookup: "posts" },
    { t: "Employee Status", f: "status", type: "uuid", lookup: "employment_statuses" },
    { t: "Employee Class", f: "class", type: "uuid", lookup: "employee_classes" },
    { t: "Home District", f: "home_district", type: "uuid", lookup: "geo_districts" },
    { t: "Gender", f: "gender", type: "text", opts: GENDERS },
    { t: "Blood Group", f: "blood_group", type: "text", opts: ["A+", "A-", "B+", "B-", "AB+", "AB-", "O+", "O-"] },
    { t: "Date of Joining", f: "joining_date", type: "date" },
    { t: "Date of Birth", f: "date_of_birth", type: "date" },
    { t: "Date of PRL", f: "prl_start_date", type: "date" },
    { t: "Employee ID", f: "employee_no", type: "text" },
    { t: "Personal File No.", f: "personal_file_no", type: "text" },
    { t: "Name (English)", f: "name", type: "text" },
  ],
  fields: [],
  custom: {
    renderNew: (close, saved) => <EmployeeForm row={null} onClose={close} onSaved={saved} />,
    renderView: (row, close) => <ProfileThenEdit id={String(row.id)} close={close} saved={close} />,
    renderEdit: (row, close, saved) => <EmployeeForm row={{ id: String(row.id) }} onClose={close} onSaved={saved} />,
  },
};

export function EmployeeRegister() {
  return <Register def={DEF} />;
}

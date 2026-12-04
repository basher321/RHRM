"use client";

import { use } from "react";
import { findItem } from "@/lib/modules";
import { REGISTERS } from "@/lib/registers";
import { NotYet } from "@/components/Screen";
import { EmployeeRegister } from "@/components/EmployeeRegister";
import { Register } from "@/components/Register";
import { SETUP_PAGES } from "@/components/admin/Settings";

export default function CrudPage({ params }: { params: Promise<{ key: string }> }) {
  const { key } = use(params);
  const k = decodeURIComponent(key);
  if (k === "emp.emp") return <EmployeeRegister />;
  const Setup = SETUP_PAGES[k];
  if (Setup) return <Setup />;
  const def = REGISTERS[k];
  if (def) return <Register key={k} def={def} />;
  return <NotYet title={findItem(k)?.it.t ?? "Not found"} />;
}

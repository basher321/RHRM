"use client";

import { use } from "react";
import { NotYet } from "@/components/Screen";
import { pageTitle } from "@/components/AppShell";
import { RolesPage } from "@/components/admin/Roles";
import { AuditTrailPage } from "@/components/admin/AuditTrail";
import { ParametersPage } from "@/components/admin/Parameters";
import { BackupPage } from "@/components/admin/Backup";
import { CompanyPage } from "@/components/admin/Company";
import { DataUploadPage } from "@/components/admin/DataUpload";
import { ManpowerPage, Stay3Page } from "@/components/Manpower";
import { PayrollPage } from "@/components/Payroll";
import { ReportCentre } from "@/components/ReportCentre";
import { Register } from "@/components/Register";
import { REGISTERS } from "@/lib/registers";

// "setup" (old link): the setup lists now open from Parameters.
const PAGE_REGISTER: Record<string, string> = { setup: "set.offices" };

export default function OtherPage({ params }: { params: Promise<{ page: string }> }) {
  const { page } = use(params);
  if (page === "roles") return <RolesPage />;
  if (page === "audit") return <AuditTrailPage />;
  if (page === "params") return <ParametersPage />;
  if (page === "backup") return <BackupPage />;
  if (page === "company") return <CompanyPage />;
  if (page === "upload") return <DataUploadPage />;
  if (page === "payroll") return <PayrollPage />;
  if (page === "reports") return <ReportCentre />;
  if (page === "manpower") return <ManpowerPage />;
  if (page === "stay3") return <Stay3Page />;
  const reg = PAGE_REGISTER[page] ? REGISTERS[PAGE_REGISTER[page] as string] : undefined;
  if (reg) return <Register key={reg.key} def={reg} />;
  return <NotYet title={pageTitle(page)} />;
}

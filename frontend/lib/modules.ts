// Module and group list copied from the design file HRMS_TECHNICAL.html (MODS, GROUPS).

export interface ModuleItem { id: string; t: string; page: string | null }
export interface Module { id: string; t: string; bn: string; items: ModuleItem[] }
export interface Group { id: string; t: string; bn: string; m: string[] }

export const MODS: Module[] = [
 {
  "id": "emp",
  "t": "Employee Information",
  "bn": "কর্মচারী তথ্য",
  "items": [
   {
    "id": "emp",
    "t": "Employee Register",
    "page": null
   }
  ]
 },
 {
  "id": "join",
  "t": "Joining & Release",
  "bn": "যোগদান ও অবমুক্তি",
  "items": [
   {
    "id": "appt",
    "t": "Appointment",
    "page": null
   },
   {
    "id": "trf",
    "t": "Transfer Posting",
    "page": null
   },
   {
    "id": "pj",
    "t": "Promotion Joining",
    "page": null
   },
   {
    "id": "pr",
    "t": "Promotion Release",
    "page": null
   },
   {
    "id": "chg",
    "t": "Charge Hand Over / Take Over",
    "page": null
   }
  ]
 },
 {
  "id": "sb",
  "t": "Service Book",
  "bn": "সার্ভিস বুক",
  "items": [
   {
    "id": "sb",
    "t": "Service Book Entry",
    "page": null
   }
  ]
 },
 {
  "id": "trf",
  "t": "Transfer and Posting",
  "bn": "বদলি ও পদায়ন",
  "items": [
   {
    "id": "req",
    "t": "Transfer Request by Employee",
    "page": null
   },
   {
    "id": "stay3",
    "t": "3+ Years at One Place",
    "page": "stay3"
   },
   {
    "id": "cancel",
    "t": "Stay / Cancel Transfer Order",
    "page": null
   }
  ]
 },
 {
  "id": "promo",
  "t": "Promotion",
  "bn": "পদোন্নতি",
  "items": [
   {
    "id": "cycle",
    "t": "December / June Promotion",
    "page": null
   },
   {
    "id": "vac",
    "t": "Vacant Post",
    "page": null
   },
   {
    "id": "info",
    "t": "Information Sheet",
    "page": null
   }
  ]
 },
 {
  "id": "man",
  "t": "Manpower Statement",
  "bn": "জনবল বিবরণী",
  "items": [
   {
    "id": "man",
    "t": "Statements",
    "page": "manpower"
   }
  ]
 },
 {
  "id": "acr",
  "t": "ACR",
  "bn": "বার্ষিক গোপনীয় প্রতিবেদন",
  "items": [
   {
    "id": "acr",
    "t": "ACR Record",
    "page": null
   },
   {
    "id": "rater",
    "t": "Rater ID Replacement",
    "page": null
   }
  ]
 },
 {
  "id": "nom",
  "t": "Nominees",
  "bn": "মনোনীত ব্যক্তি",
  "items": [
   {
    "id": "nom",
    "t": "Nominee Register",
    "page": null
   }
  ]
 },
 {
  "id": "fix",
  "t": "Pay Fixation",
  "bn": "বেতন নির্ধারণ",
  "items": [
   {
    "id": "fix",
    "t": "Pay Fixation",
    "page": null
   }
  ]
 },
 {
  "id": "att",
  "t": "Attendance",
  "bn": "উপস্থিতি",
  "items": [
   {
    "id": "att",
    "t": "Attendance Log",
    "page": null
   }
  ]
 },
 {
  "id": "train",
  "t": "Training Information",
  "bn": "প্রশিক্ষণ",
  "items": [
   {
    "id": "cal",
    "t": "Yearly Training Calendar",
    "page": null
   },
   {
    "id": "hist",
    "t": "Employee Training History",
    "page": null
   },
   {
    "id": "rq",
    "t": "Requisition and Nomination",
    "page": null
   }
  ]
 },
 {
  "id": "med",
  "t": "Medical Aid / Hospitalization",
  "bn": "চিকিৎসা সহায়তা",
  "items": [
   {
    "id": "rules",
    "t": "Claim Types and Rules",
    "page": null
   },
   {
    "id": "reg",
    "t": "Claim Register",
    "page": null
   }
  ]
 },
 {
  "id": "ach",
  "t": "Special Achievement & Reward",
  "bn": "বিশেষ অর্জন ও পুরস্কার",
  "items": [
   {
    "id": "a",
    "t": "Special Achievement",
    "page": null
   },
   {
    "id": "r",
    "t": "Reward",
    "page": null
   }
  ]
 },
 {
  "id": "leave",
  "t": "Leave Account",
  "bn": "ছুটির হিসাব",
  "items": [
   {
    "id": "acc",
    "t": "Leave Account",
    "page": null
   },
   {
    "id": "setup",
    "t": "Leave Type Setup",
    "page": null
   }
  ]
 },
 {
  "id": "comp",
  "t": "Complaint / Audit / Show Cause",
  "bn": "অভিযোগ ও অডিট",
  "items": [
   {
    "id": "comp",
    "t": "Audit Observation Register",
    "page": null
   }
  ]
 },
 {
  "id": "pf",
  "t": "Provident Fund",
  "bn": "ভবিষ্যৎ তহবিল",
  "items": [
   {
    "id": "idx",
    "t": "New Indexing Register",
    "page": null
   },
   {
    "id": "chart",
    "t": "Employee PF Chart",
    "page": null
   },
   {
    "id": "ledger",
    "t": "PF Ledger",
    "page": null
   },
   {
    "id": "bal",
    "t": "PF Balancing Register",
    "page": null
   }
  ]
 },
 {
  "id": "sup",
  "t": "Superannuation Fund",
  "bn": "অবসর সুবিধা",
  "items": [
   {
    "id": "prl",
    "t": "PRL Sanction",
    "page": null
   },
   {
    "id": "enc",
    "t": "Leave Encashment",
    "page": null
   },
   {
    "id": "grat",
    "t": "Gratuity",
    "page": null
   },
   {
    "id": "pen",
    "t": "Pension",
    "page": null
   },
   {
    "id": "bon",
    "t": "Bonus and LFA",
    "page": null
   }
  ]
 },
 {
  "id": "wel",
  "t": "Employee Welfare Fund",
  "bn": "কল্যাণ তহবিল",
  "items": [
   {
    "id": "sch",
    "t": "Educational Scholarship",
    "page": null
   },
   {
    "id": "don",
    "t": "Donation",
    "page": null
   }
  ]
 },
 {
  "id": "adv",
  "t": "Advance against PF",
  "bn": "পিএফ অগ্রিম",
  "items": [
   {
    "id": "adv",
    "t": "PF Advance Application",
    "page": null
   }
  ]
 },
 {
  "id": "grant",
  "t": "Final PF Grant Letter",
  "bn": "চূড়ান্ত পিএফ মঞ্জুরি",
  "items": [
   {
    "id": "g",
    "t": "Final PF Grant",
    "page": null
   }
  ]
 },
 {
  "id": "loan",
  "t": "Loan",
  "bn": "ঋণ",
  "items": [
   {
    "id": "app",
    "t": "Application",
    "page": null
   },
   {
    "id": "san",
    "t": "Sanction Letter",
    "page": null
   },
   {
    "id": "led",
    "t": "Loan Accounting",
    "page": null
   }
  ]
 },
 {
  "id": "sal",
  "t": "Salary and Allowances",
  "bn": "বেতন ও ভাতা",
  "items": [
   {
    "id": "st",
    "t": "Salary Statement",
    "page": null
   },
   {
    "id": "lunch",
    "t": "Lunch Subsidy",
    "page": null
   },
   {
    "id": "ta",
    "t": "T.A. Bill",
    "page": null
   }
  ]
 },
 {
  "id": "tax",
  "t": "Income Tax",
  "bn": "আয়কর",
  "items": [
   {
    "id": "broad",
    "t": "Broad Sheet",
    "page": null
   }
  ]
 },
 {
  "id": "disc",
  "t": "Disciplinary Action",
  "bn": "শৃঙ্খলামূলক ব্যবস্থা",
  "items": [
   {
    "id": "int",
    "t": "Internal Audit Report",
    "page": null
   },
   {
    "id": "p1",
    "t": "Part-1 / Special Audit Objection",
    "page": null
   },
   {
    "id": "bb",
    "t": "Bangladesh Bank Audit Report",
    "page": null
   },
   {
    "id": "ca",
    "t": "Commercial Audit Report",
    "page": null
   },
   {
    "id": "ret",
    "t": "Retired Employees Liabilities",
    "page": null
   }
  ]
 },
 {
  "id": "payroll",
  "t": "Payroll",
  "bn": "পে-রোল",
  "items": [
   {
    "id": "payroll",
    "t": "Payroll",
    "page": "payroll"
   }
  ]
 },
 {
  "id": "reports",
  "t": "Reports",
  "bn": "প্রতিবেদন",
  "items": [
   {
    "id": "reports",
    "t": "Report Centre",
    "page": "reports"
   }
  ]
 }
];

export const GROUPS: Group[] = [
 {
  "id": "g1",
  "t": "Personal Records",
  "bn": "ব্যক্তিগত নথি",
  "m": [
   "emp",
   "join",
   "sb",
   "nom"
  ]
 },
 {
  "id": "g2",
  "t": "Career and Posting",
  "bn": "কর্মজীবন ও পদায়ন",
  "m": [
   "trf",
   "promo",
   "man",
   "acr"
  ]
 },
 {
  "id": "g3",
  "t": "Attendance, Leave and Training",
  "bn": "উপস্থিতি, ছুটি ও প্রশিক্ষণ",
  "m": [
   "att",
   "leave",
   "train",
   "ach"
  ]
 },
 {
  "id": "g4",
  "t": "Pay and Tax",
  "bn": "বেতন ও কর",
  "m": [
   "payroll",
   "fix",
   "sal",
   "tax"
  ]
 },
 {
  "id": "g5",
  "t": "Funds and Loans",
  "bn": "তহবিল ও ঋণ",
  "m": [
   "pf",
   "adv",
   "grant",
   "loan"
  ]
 },
 {
  "id": "g6",
  "t": "Retirement and Welfare",
  "bn": "অবসর ও কল্যাণ",
  "m": [
   "sup",
   "wel",
   "med"
  ]
 },
 {
  "id": "g7",
  "t": "Discipline and Audit",
  "bn": "শৃঙ্খলা ও অডিট",
  "m": [
   "comp",
   "disc"
  ]
 },
 {
  "id": "g8",
  "t": "Reports",
  "bn": "প্রতিবেদন",
  "m": [
   "reports"
  ]
 }
];

export const itemKey = (m: Module, it: ModuleItem): string => m.id + "." + it.id;
export const itemPage = (m: Module, it: ModuleItem): string => it.page ?? "crud:" + itemKey(m, it);
export const grpOf = (id: string): Group | undefined => GROUPS.find((g) => g.m.includes(id));
export function findItem(key: string): { m: Module; it: ModuleItem } | undefined {
  for (const m of MODS) for (const it of m.items) if (itemKey(m, it) === key) return { m, it };
  return undefined;
}

/** Permission resource behind each design module: the sidebar shows a module only when the
 * user has 'view' on it (design: perm(m.id, 'R')). */
export const MOD_RESOURCE: Record<string, string> = {
  emp: "employee_records",
  join: "service_events",
  sb: "service_events",
  trf: "transfers",
  promo: "promotions",
  man: "employee_records",
  acr: "acr",
  nom: "nominees",
  fix: "pay_fixation",
  att: "attendance",
  train: "training",
  med: "medical_claims",
  ach: "rewards",
  leave: "leave",
  comp: "audit_observations",
  pf: "provident_fund",
  sup: "superannuation",
  wel: "welfare_fund",
  adv: "provident_fund",
  grant: "provident_fund",
  loan: "loans",
  sal: "salary_allowances",
  tax: "income_tax",
  disc: "disciplinary_cases",
  payroll: "payroll_runs",
  reports: "reports",
};

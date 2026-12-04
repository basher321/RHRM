// Default field help of the design file (HELP and helpOf() in HRMS_TECHNICAL.html): used when
// a field has no help of its own and none is kept in the database (Setup > Field help).

const HELP: [RegExp, string][] = [
  [/date of birth/i, "As per SSC / Class VIII certificate and NID. If they differ, note the other date in Comments."],
  [/^nid/i, "10, 13 or 17 digit National ID number. Attach a scan under Documents."],
  [/mobile/i, "11 digits starting with 01, e.g. 01712345678."],
  [/basic pay/i, "Monthly basic salary in BDT as per the pay scale."],
  [/pf contribution/i, "Percent of basic pay. Allowed range is 5% to 25%. Deduction stops after PRL."],
  [/e-tin/i, "12 digit TIN from the tax certificate, if available."],
  [/date of prl/i, "Filled automatically from date of birth (59 years). You can override it."],
  [/date of retirement/i, "Filled automatically from date of birth (60 years). You can override it."],
  [/place of posting/i, "Choose the branch, zone or office where the employee is currently posted."],
  [/classification/i, "1st part: rule violation, charge sheet. 2nd part: show cause. 3rd part: no objection."],
  [/email/i, "Official or personal e-mail address."],
];

/** Design help for a field: label, kind of input, money flag and whether it is required. */
export function designHelp(label: string, kind: "select" | "date" | "number" | "text", money: boolean, req: boolean): string {
  const hit = HELP.find(([re]) => re.test(label));
  const base = hit
    ? hit[1]
    : kind === "select"
      ? "Choose one option from the list."
      : kind === "date"
        ? "Pick a date from the calendar."
        : kind === "number"
          ? "Numbers only." + (money ? " Amount in BDT." : "")
          : "Enter " + label.toLowerCase() + ".";
  return base + (req ? " Required." : "");
}

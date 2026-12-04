"""The bank salary file (spec 41 H): one CSV for a finalised pay run, non-held employees
only, with the full account number. The format is defined in one place (BANK_FILE_COLUMNS,
bank_file_rows) so it can follow whatever RAKUB's bank asks for (CONFIRM WITH RAKUB).
Account numbers come only from hr.salary_statement_with_accounts (approve on payroll_runs;
it writes a sensitive_reveals row) and are never logged."""

import csv
import io
from typing import Any

from app.reporting.stamp import taka

BANK_FILE_COLUMNS = (
    "account_no",
    "account_name",
    "amount",
    "reference",
    "bank_name",
    "branch_name",
    "routing_no",
)


def bank_file_rows(run_no: str, rows: list[dict[str, Any]]) -> list[list[str]]:
    out: list[list[str]] = []
    for r in rows:
        if r.get("held") or not r.get("account_no"):
            continue
        out.append(
            [
                str(r["account_no"]),
                str(r.get("name_en") or ""),
                f"{taka(r['net_poisha']):.2f}",
                f"{run_no}-{r['employee_no']}",
                str(r.get("bank_name") or ""),
                str(r.get("branch_name") or ""),
                str(r.get("routing_no") or ""),
            ]
        )
    return out


def to_csv(stamp_line: str, rows: list[list[str]]) -> bytes:
    buf = io.StringIO()
    buf.write(stamp_line + "\r\n")
    w = csv.writer(buf, lineterminator="\r\n")
    w.writerow(BANK_FILE_COLUMNS)
    w.writerows(rows)
    return buf.getvalue().encode("utf-8-sig")

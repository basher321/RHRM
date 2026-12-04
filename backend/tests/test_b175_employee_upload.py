"""b175: Data Upload of serving employees - a CSV dry run reports every row and saves
nothing; a bad row (unknown designation) makes the commit import nothing; an Excel file
with the same columns imports the employee with posting, class and status."""

import csv
import io

from openpyxl import Workbook

from app.db import fetch_one, fetch_val
from app.services.employee_import import EMPLOYEE_CSV_COLUMNS
from tests.conftest import AuthEnv, as_user, make_offices
from tests.test_b35_list_search import hr_headers

URL = "/api/v1/admin/employees/import"


def row(no: str, office: str, district: str, designation: str = "officer") -> dict[str, str]:
    return {
        "employee_no": no,
        "name_en": f"Upload {no}",
        "name_bn": "",
        "father_name_en": "Father",
        "mother_name_en": "Mother",
        "spouse_name_en": "",
        "date_of_birth": "04/03/1985",
        "gender": "Male",
        "religion_code": "",
        "blood_group": "b+",
        "marital_status": "married",
        "mobile": "01700001750",
        "email": "",
        "home_district_code": district,
        "joining_date": "2010-07-01",
        "permanent_address": "Village X, PO Y",
        "mailing_address": "",
        "office_code": office,
        "designation_code": designation,
        "post_code": "second_officer",
        "class_code": "",
        "status_code": "",
        "posted_since": "2022-01-01",
    }


def as_csv(rows: list[dict[str, str]]) -> bytes:
    out = io.StringIO()
    w = csv.DictWriter(out, fieldnames=EMPLOYEE_CSV_COLUMNS)
    w.writeheader()
    w.writerows(rows)
    return out.getvalue().encode("utf-8")


async def test_employee_upload(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B175")
    await as_user(auth_env.conn, auth_env.superadmin_id)
    office = await fetch_one(
        auth_env.conn,
        "SELECT o.office_code, d.code AS district FROM hr.offices o JOIN hr.geo_districts d"
        " ON d.id = o.geo_district_id WHERE o.id = %s",
        (offices["branch_a"],),
    )
    assert office is not None
    code, district = office["office_code"], office["district"]
    hr = await hr_headers(auth_env, "b175_hr", {"employee_records": ("view", "create", "edit")})
    client = auth_env.client

    good, bad = row("B175-1", code, district), row("B175-2", code, district, designation="no_such")
    files = {"file": ("staff.csv", as_csv([good, bad]), "text/csv")}
    r = await client.post(URL, files=files, headers=hr)
    assert r.status_code == 200, r.text
    report = r.json()
    assert report["rows"] == 2 and report["failed"] == 1 and not report["committed"]
    assert report["results"][0]["result"] == "ok" and "designation_code" in report["results"][1]["result"]
    assert (
        await fetch_val(auth_env.conn, "SELECT count(*) FROM hr.employees WHERE employee_no LIKE 'B175-%%'")
        == 0
    )

    r = await client.post(URL, params={"commit": "true"}, files=files, headers=hr)
    assert r.status_code == 422, r.text
    assert (
        await fetch_val(auth_env.conn, "SELECT count(*) FROM hr.employees WHERE employee_no LIKE 'B175-%%'")
        == 0
    )

    book = Workbook()
    sheet = book.active
    assert sheet is not None
    sheet.append(list(EMPLOYEE_CSV_COLUMNS))
    sheet.append([good[c] or None for c in EMPLOYEE_CSV_COLUMNS])
    buf = io.BytesIO()
    book.save(buf)
    xlsx = {"file": ("staff.xlsx", buf.getvalue(), "application/octet-stream")}
    r = await client.post(URL, params={"commit": "true"}, files=xlsx, headers=hr)
    assert r.status_code == 200, r.text
    assert r.json()["committed"] and r.json()["failed"] == 0

    emp = await fetch_one(
        auth_env.conn,
        "SELECT e.id, e.date_of_birth::text AS dob, e.current_office_id, e.blood_group,"
        " s.status_code, c.class_code"
        " FROM hr.employees e JOIN hr.employment_statuses s ON s.id = e.current_status_id"
        " JOIN hr.employee_classes c ON c.id = e.current_class_id WHERE e.employee_no = 'B175-1'",
    )
    assert emp is not None
    assert emp["dob"] == "1985-03-04" and emp["current_office_id"] == offices["branch_a"]
    assert (
        emp["blood_group"] == "B+" and emp["status_code"] == "employed" and emp["class_code"] == "permanent"
    )
    since = await fetch_val(
        auth_env.conn,
        "SELECT effective_from::text FROM hr.employee_postings WHERE employee_id = %s",
        (emp["id"],),
    )
    assert since == "2022-01-01"

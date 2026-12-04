"""b137: the catalogue lists only reports the user may run; running another gives 403.

This module also holds the report helpers used by b138-b150."""

import uuid
from typing import Any

from tests.conftest import AuthEnv, make_offices
from tests.test_b35_list_search import hr_headers, make_employee

RUN = "/api/v1/reports/{code}/run"
BLOOD = "r25t05"  # Blood Group Wise Employee List (hr.v_employee_lists, parameter office)


async def report_env(auth_env: AuthEnv, prefix: str) -> tuple[dict[str, uuid.UUID], dict[str, str]]:
    """Offices with an employee in each branch (one with a Bengali name) and a reporter
    with employee_records view for all offices."""
    offices = await make_offices(auth_env, prefix)
    await make_employee(auth_env, f"{prefix}-1", offices["branch_a"], "আলম")
    await make_employee(auth_env, f"{prefix}-2", offices["branch_b"], f"{prefix} Second")
    headers = await hr_headers(auth_env, f"{prefix.lower()}_rep", {"employee_records": ("view",)})
    return offices, headers


async def queue_file(
    auth_env: AuthEnv, headers: dict[str, str], fmt: str, params: dict[str, Any], code: str = BLOOD
) -> str:
    r = await auth_env.client.post(
        RUN.format(code=code), json={"params": params, "format": fmt}, headers=headers
    )
    assert r.status_code == 202, r.text
    return str(r.json()["run_id"])


async def finished(auth_env: AuthEnv, headers: dict[str, str], run_id: str) -> dict[str, Any]:
    await auth_env.app.state.reports.drain()
    r = await auth_env.client.get(f"/api/v1/report-runs/{run_id}", headers=headers)
    assert r.status_code == 200, r.text
    return r.json()


async def file_of(auth_env: AuthEnv, headers: dict[str, str], run_id: str) -> bytes:
    run = await finished(auth_env, headers, run_id)
    assert run["status"] == "done", run
    r = await auth_env.client.get(f"/api/v1/report-runs/{run_id}/file", headers=headers)
    assert r.status_code == 200, r.text
    assert r.headers["cache-control"] == "no-store" and "attachment" in r.headers["content-disposition"]
    return r.content


async def test_catalogue(auth_env: AuthEnv) -> None:
    _, headers = await report_env(auth_env, "B137")
    client = auth_env.client
    r = await client.get("/api/v1/reports/catalogue", headers=headers)
    assert r.status_code == 200, r.text
    codes = {rep["report_code"] for g in r.json() for rep in g["reports"]}
    assert BLOOD in codes and "r25a" in codes
    assert "r25l" not in codes  # PF statement: provident_fund
    assert "bank_salary_file" not in codes

    r = await client.get(f"/api/v1/reports/{BLOOD}", headers=headers)
    assert r.status_code == 200 and r.json()["parameters"][0]["name"] == "office"

    r = await client.post(RUN.format(code="r25l"), json={"params": {}, "format": "screen"}, headers=headers)
    assert r.status_code == 403
    r = await client.post(RUN.format(code="no_such"), json={"params": {}}, headers=headers)
    assert r.status_code == 404

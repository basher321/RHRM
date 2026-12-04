"""b149: ad-hoc preview, save (private and shared), and run as XLSX; another user sees the
shared saved report but not the private one."""

import io

from openpyxl import load_workbook

from tests.conftest import AuthEnv
from tests.test_b35_list_search import hr_headers
from tests.test_b137_catalogue import file_of, report_env

DEFINITION = {
    "columns": ["employee_no", "name_en", "office_name_en"],
    "filters": [{"column": "employee_no", "op": "starts_with", "value": "B149-"}],
    "sort": [{"column": "employee_no", "dir": "asc"}],
}


async def test_adhoc(auth_env: AuthEnv) -> None:
    await report_env(auth_env, "B149")
    client = auth_env.client
    grants = {"employee_records": ("view",), "adhoc_reports": ("view",)}
    a = await hr_headers(auth_env, "b149_a", grants)
    b = await hr_headers(auth_env, "b149_b", grants)

    r = await client.get("/api/v1/adhoc/datasets", headers=a)
    assert r.status_code == 200 and any(d["dataset_code"] == "employees" for d in r.json())
    r = await client.get("/api/v1/adhoc/datasets/employees/columns", headers=a)
    assert any(c["column_name"] == "employee_no" for c in r.json())

    r = await client.post(
        "/api/v1/adhoc/preview", json={"dataset_code": "employees", "definition": DEFINITION}, headers=a
    )
    assert r.status_code == 200, r.text
    assert [x["employee_no"] for x in r.json()["rows"]] == ["B149-1", "B149-2"]
    assert r.json()["columns"][0]["label"] == "Employee No."

    ids = {}
    for name, shared in (("B149 private", False), ("B149 shared", True)):
        r = await client.post(
            "/api/v1/adhoc/saved",
            json={"name": name, "dataset_code": "employees", "definition": DEFINITION, "is_shared": shared},
            headers=a,
        )
        assert r.status_code == 201, r.text
        ids[name] = r.json()["id"]

    r = await client.get("/api/v1/adhoc/saved", headers=b)
    names = {x["name"] for x in r.json()}
    assert "B149 shared" in names and "B149 private" not in names

    r = await client.post(f"/api/v1/adhoc/saved/{ids['B149 shared']}/run", json={"format": "xlsx"}, headers=b)
    assert r.status_code == 202, r.text
    ws = load_workbook(io.BytesIO(await file_of(auth_env, b, r.json()["run_id"]))).active
    values = [c.value for row in ws.iter_rows() for c in row if c.value is not None]
    assert "B149-1" in values and "B149-2" in values

    r = await client.post(
        "/api/v1/adhoc/run",
        json={"dataset_code": "employees", "definition": DEFINITION, "format": "csv"},
        headers=a,
    )
    assert r.status_code == 202, r.text
    assert "B149-2" in (await file_of(auth_env, a, r.json()["run_id"])).decode("utf-8-sig")

    saved = next(
        x for x in (await client.get("/api/v1/adhoc/saved", headers=a)).json() if x["name"] == "B149 private"
    )
    r = await client.patch(
        f"/api/v1/adhoc/saved/{saved['id']}", json={"version": saved["version"], "is_shared": True}, headers=a
    )
    assert r.status_code == 200 and r.json()["is_shared"] is True

"""b116: a new component version from a date closes the open one the day before; an unused
version can be patched; patching a version used by a pay run is refused."""

from typing import Any

from tests.conftest import AuthEnv
from tests.test_b111_fixation import calendar, new_run, officer, pay_env, step


async def test_versions(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B116")
    client = auth_env.client
    h = pe.maker

    r = await client.post(
        "/api/v1/pay-components",
        json={
            "component_code": "B116_ALLOW",
            "name_en": "B116 Allowance",
            "component_kind": "earning",
            "is_taxable": True,
            "payslip_order": 150,
        },
        headers=h,
    )
    assert r.status_code == 201, r.text
    comp_id = r.json()["id"]
    url = f"/api/v1/pay-components/{comp_id}/versions"
    v1: dict[str, Any] = {
        "effective_from": "2020-01-01",
        "calc_type": "fixed",
        "fixed_poisha": 50000,
        "processing_order": 30,
        "proration": "none",
    }
    r = await client.post(url, json=v1, headers=h)
    assert r.status_code == 201, r.text
    first = r.json()

    r = await client.post(url, json={**v1, "effective_from": "2026-12-01", "fixed_poisha": 60000}, headers=h)
    assert r.status_code == 201, r.text
    second = r.json()

    r = await client.get(f"/api/v1/pay-components/{comp_id}", headers=h)
    assert r.status_code == 200, r.text
    versions = {v["id"]: v for v in r.json()["versions"]}
    assert versions[first["id"]]["effective_to"] == "2026-12-01"
    assert versions[second["id"]]["effective_to"] is None

    # Put it in the officers' group and use it in a November run.
    groups = await client.get("/api/v1/pay-groups", params={"f.code.eq": "officers_all"}, headers=h)
    group_id = groups.json()["items"][0]["id"]
    r = await client.put(
        f"/api/v1/pay-groups/{group_id}/components", json={"items": [{"component_id": comp_id}]}, headers=h
    )
    assert r.status_code == 200, r.text
    emp = await officer(auth_env, pe, "B116-1", "B116 Officer")
    run = await new_run(auth_env, pe, await calendar(auth_env, pe))
    r = await step(auth_env, h, run, "calculate")
    assert r.status_code == 200, r.text
    r = await client.get(f"/api/v1/pay-runs/{run['id']}/employees/{emp}", headers=h)
    lines = {ln["component_code"]: ln for ln in r.json()["lines"]}
    assert lines["B116_ALLOW"]["amount_poisha"] == 50000

    # The used version is locked; the unused one can change.
    r = await client.get(f"/api/v1/pay-components/{comp_id}", headers=h)
    versions = {v["id"]: v for v in r.json()["versions"]}
    assert versions[first["id"]]["used_by_run"] is True
    r = await client.patch(
        f"/api/v1/pay-component-versions/{first['id']}",
        json={"version": versions[first["id"]]["version"], "fixed_poisha": 1},
        headers=h,
    )
    assert r.status_code == 409, r.text
    assert r.json()["error"]["code"] == "version_in_use"
    r = await client.patch(
        f"/api/v1/pay-component-versions/{second['id']}",
        json={"version": versions[second["id"]]["version"], "fixed_poisha": 65000},
        headers=h,
    )
    assert r.status_code == 200, r.text
    assert r.json()["fixed_poisha"] == 65000

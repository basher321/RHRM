"""b117: a new pay group with an eligibility rule (designation officer) and an individual
addition both show in /employees/{id}/pay-components (sources 'group' and 'employee'); an
employee override of a component whose override_level is 'none' gives 422. The employee's
payroll is 'officers'."""

from tests.conftest import AuthEnv
from tests.test_b111_fixation import officer, officers_payroll, pay_env


async def component(auth_env: AuthEnv, h: dict[str, str], code: str, level: str) -> str:
    client = auth_env.client
    r = await client.post(
        "/api/v1/pay-components",
        json={"component_code": code, "name_en": code, "component_kind": "earning"},
        headers=h,
    )
    assert r.status_code == 201, r.text
    cid = r.json()["id"]
    r = await client.post(
        f"/api/v1/pay-components/{cid}/versions",
        json={
            "effective_from": "2000-01-01",
            "calc_type": "fixed",
            "fixed_poisha": 10000,
            "processing_order": 30,
            "override_level": level,
        },
        headers=h,
    )
    assert r.status_code == 201, r.text
    return cid


async def test_groups(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B117")
    client = auth_env.client
    h = pe.maker
    emp = await officer(auth_env, pe, "B117-1", "B117 Officer", bank=False)

    payroll = await officers_payroll(auth_env, pe)
    r = await client.get(f"/api/v1/employees/{emp}/payroll", params={"date": "2026-11-30"}, headers=h)
    assert r.status_code == 200, r.text
    assert r.json()["id"] == payroll

    r = await client.post(
        "/api/v1/pay-groups",
        json={"group_code": "b117_grp", "name_en": "B117 group", "payroll_id": payroll},
        headers=h,
    )
    assert r.status_code == 201, r.text
    group = r.json()["id"]
    r = await client.post(
        f"/api/v1/pay-groups/{group}/rules",
        json={"designation_codes": ["officer"], "effective_from": "2000-01-01"},
        headers=h,
    )
    assert r.status_code == 201, r.text
    assert r.json()["designation_codes"] == ["officer"]
    grp_comp = await component(auth_env, h, "B117_GRP", "none")
    r = await client.put(
        f"/api/v1/pay-groups/{group}/components", json={"items": [{"component_id": grp_comp}]}, headers=h
    )
    assert r.status_code == 200, r.text

    own_comp = await component(auth_env, h, "B117_OWN", "employee")
    r = await client.post(
        f"/api/v1/employees/{emp}/pay-components",
        json={
            "component_id": own_comp,
            "override_fixed_poisha": 25000,
            "effective_from": "2026-01-01",
            "reason": "Special duty",
        },
        headers=h,
    )
    assert r.status_code == 201, r.text

    r = await client.get(f"/api/v1/employees/{emp}/pay-components", params={"date": "2026-11-30"}, headers=h)
    assert r.status_code == 200, r.text
    by_code = {i["component_code"]: i for i in r.json()["items"]}
    assert by_code["B117_GRP"]["source"] == "group"
    assert (
        by_code["B117_OWN"]["source"] == "employee" and by_code["B117_OWN"]["override_fixed_poisha"] == 25000
    )
    assert "BASIC" in by_code

    # An override of a group component whose level is 'none'.
    r = await client.post(
        f"/api/v1/employees/{emp}/pay-components",
        json={
            "component_id": grp_comp,
            "override_fixed_poisha": 1,
            "effective_from": "2026-01-01",
            "reason": "Not allowed",
        },
        headers=h,
    )
    assert r.status_code == 422, r.text

    # A group override on a 'none' component is refused too.
    r = await client.put(
        f"/api/v1/pay-groups/{group}/components",
        json={"items": [{"component_id": grp_comp, "override_fixed_poisha": 5}]},
        headers=h,
    )
    assert r.status_code == 422, r.text

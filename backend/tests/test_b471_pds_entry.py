"""b471 (spec 47): the PDS fields can be entered. PDS details are written field by field;
the cash security account and spouse / child NIDs are stored encrypted (only the last 4
come back, never the encrypted bytes); address changes keep the address parts; education
takes session / roll; the training history takes title / evaluation. Made-up values only."""

from app.db import fetch_val
from tests.conftest import AuthEnv, as_user, make_offices
from tests.test_b35_list_search import hr_headers, make_employee


async def test_pds_entry(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B471")
    eid = await make_employee(auth_env, "B471-1", offices["branch_a"], "B471 Person")
    hr = await hr_headers(
        auth_env,
        "b471_hr",
        {"employee_records": ("view", "create", "edit"), "training": ("view", "create", "edit")},
    )
    viewer = await hr_headers(auth_env, "b471_view", {"employee_records": ("view",)})
    client = auth_env.client
    base = f"/api/v1/employees/{eid}"

    # PDS details: nothing yet, then written field by field.
    r = await client.get(f"{base}/pds-details", headers=hr)
    assert r.status_code == 200 and r.json() == {}, r.text
    r = await client.put(
        f"{base}/pds-details", json={"birth_place": "Testpur", "police_verification": "yes"}, headers=viewer
    )
    assert r.status_code == 403, r.text
    r = await client.put(
        f"{base}/pds-details",
        json={"birth_place": "Testpur", "police_verification": "yes", "surety_amount_poisha": 5000000},
        headers=hr,
    )
    assert r.status_code == 200, r.text
    r = await client.put(f"{base}/pds-details", json={"hobby": "Reading", "birth_place": None}, headers=hr)
    assert r.status_code == 200, r.text
    d = r.json()
    assert d["hobby"] == "Reading" and d["birth_place"] is None and d["police_verification"] == "yes"
    assert d["surety_amount_poisha"] == 5000000
    r = await client.put(f"{base}/pds-details", json={"police_verification": "maybe"}, headers=hr)
    assert r.status_code == 422, r.text

    r = await client.put(f"{base}/cash-security", json={"value": "9900112233"}, headers=hr)
    assert r.status_code == 200 and r.json() == {"cash_security_account_last4": "2233"}, r.text
    r = await client.get(f"{base}/pds-details", headers=hr)
    assert r.json()["cash_security_account_last4"] == "2233"
    assert "cash_security_account_enc" not in r.json()

    # Spouse with NID; NID-only change; bad NID refused.
    r = await client.post(
        f"{base}/spouses",
        json={
            "name_en": "B471 Spouse",
            "gender": "female",
            "relation": "wife",
            "nid": "1234567890",
            "organisation": "Test School",
        },
        headers=hr,
    )
    assert r.status_code == 201, r.text
    spouse = r.json()
    assert spouse["nid_last4"] == "7890" and "nid_enc" not in spouse and "nid" not in spouse
    r = await client.patch(
        f"/api/v1/employee-spouses/{spouse['id']}",
        json={"version": spouse["version"], "nid": "1234567890123"},
        headers=hr,
    )
    assert r.status_code == 200 and r.json()["nid_last4"] == "0123", r.text
    r = await client.patch(
        f"/api/v1/employee-spouses/{spouse['id']}",
        json={"version": spouse["version"], "mobile": "01700000000"},
        headers=hr,
    )
    assert r.status_code == 200 and r.json()["nid_last4"] == "0123", r.text  # NID kept
    r = await client.post(f"{base}/spouses", json={"name_en": "X", "nid": "12345"}, headers=hr)
    assert r.status_code == 422, r.text

    r = await client.post(
        f"{base}/children",
        json={
            "name_en": "B471 Child",
            "gender": "male",
            "date_of_birth": "2021-10-13",
            "is_disabled": False,
            "last_qualification": "Class V",
        },
        headers=hr,
    )
    assert r.status_code == 201 and r.json()["nid_last4"] is None, r.text
    r = await client.get(f"{base}/children", headers=viewer)
    assert [c["name_en"] for c in r.json()] == ["B471 Child"]

    # Address parts kept by an address change.
    r = await client.post(
        f"{base}/address-changes",
        json={
            "kind": "permanent",
            "effective_from": "2020-01-01",
            "village": "Test Village",
            "union_ward": "Ward No-2",
        },
        headers=hr,
    )
    assert r.status_code == 201, r.text
    current = [a for a in r.json() if a["address_kind"] == "permanent" and a["effective_to"] is None][0]
    assert current["village"] == "Test Village" and current["line_en"] == "B471-1 permanent road"

    # Education session / roll; training title / evaluation.
    await as_user(auth_env.conn, auth_env.superadmin_id)
    masters = str(
        await fetch_val(auth_env.conn, "SELECT id FROM hr.exam_levels WHERE level_code = 'masters'")
    )
    r = await client.post(
        f"{base}/education",
        json={
            "exam_level_id": masters,
            "exam_name": "M.Sc.",
            "institution": "B471 University",
            "passing_year": 2010,
            "result_type": "class",
            "result_text": "First",
            "duration_years": 1,
            "session_text": "2008-09",
            "exam_roll": "12345",
        },
        headers=hr,
    )
    assert r.status_code == 201 and r.json()["session_text"] == "2008-09", r.text
    r = await client.post(
        "/api/v1/registers/train.hist",
        json={
            "employee_id": str(eid),
            "course_title": "Training",
            "title_text": "Credit Management",
            "evaluation_text": "Good",
        },
        headers=hr,
    )
    assert r.status_code == 201, r.text
    assert r.json()["title_text"] == "Credit Management" and r.json()["evaluation_text"] == "Good"

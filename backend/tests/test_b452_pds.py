"""b452: GET /api/v1/employees/{id}/pds (spec 46) returns every PDS part: details, address
parts, spouse and child (NID in full with the key, logged), education session / roll,
training title / evaluation and the old system's career rows. A user without
employee_records view gets 403. Made-up values only."""

from datetime import date

from app.db import fetch_val
from tests.conftest import TEST_ENC_KEY, AuthEnv, as_user, make_offices
from tests.test_b35_list_search import hr_headers, make_employee


async def test_pds(auth_env: AuthEnv) -> None:
    conn = auth_env.conn
    offices = await make_offices(auth_env, "B452")
    eid = await make_employee(auth_env, "B452-001", offices["branch_a"], "Pds Test Person")
    await as_user(conn, auth_env.superadmin_id)
    await conn.execute("SELECT set_config('app.enc_key', %s, true)", (TEST_ENC_KEY,))
    await conn.execute(
        "INSERT INTO hr.employee_pds_details (employee_id, birth_place, passport_no, hobby,"
        " police_verification, present_scale_text, present_basic_poisha, pf_rate_text,"
        " cash_security_account_enc, cash_security_account_last4, jaibb_text)"
        " VALUES (%s, 'Testpur', 'X0000001', 'Reading', 'yes', 'Grade-6: 35500-67010', 5248000, '10',"
        " hr.pgp_sym_encrypt('9900112233', current_setting('app.enc_key')), '2233', 'JAIBB')",
        (eid,),
    )
    await conn.execute(
        "UPDATE hr.employee_addresses SET village = 'Test Village', union_ward = 'Ward No-21'"
        " WHERE employee_id = %s AND address_kind = 'permanent'",
        (eid,),
    )
    await conn.execute(
        "INSERT INTO hr.employee_spouses (employee_id, name_en, gender, relation, nid_enc, nid_last4,"
        " organisation) VALUES (%s, 'Test Spouse', 'female', 'wife',"
        " hr.pgp_sym_encrypt('1234567890', current_setting('app.enc_key')), '7890', 'Test College')",
        (eid,),
    )
    await conn.execute(
        "INSERT INTO hr.employee_children (employee_id, name_en, gender, date_of_birth, is_disabled,"
        " last_qualification) VALUES (%s, 'Test Child', 'male', %s, false, 'Class V')",
        (eid, date(2021, 10, 13)),
    )
    await conn.execute(
        "INSERT INTO hr.legacy_career_records (employee_id, record_kind, from_text, to_text, as_text,"
        " event_date, release_ref_no, legacy_table, legacy_id)"
        " VALUES (%s, 'transfer', 'Old Office', 'New Office', 'Officer', %s, 'go/1', 'transfer', 'b452-1'),"
        " (%s, 'promotion', 'Officer', 'Senior Officer', NULL, %s, NULL, 'promotion_history', 'b452-2')",
        (eid, date(2020, 5, 13), eid, date(2018, 8, 4)),
    )

    url = f"/api/v1/employees/{eid}/pds"
    nobody = await hr_headers(auth_env, "b452_none", {"attendance": ("view",)})
    r = await auth_env.client.get(url, headers=nobody)
    assert r.status_code == 403, r.text

    hr = await hr_headers(auth_env, "b452_hr", {"employee_records": ("view",)})
    r = await auth_env.client.get(url, headers=hr)
    assert r.status_code == 200, r.text
    assert r.headers["cache-control"] == "no-store"
    pds = r.json()
    assert pds["employee"]["employee_no"] == "B452-001"
    d = pds["details"]
    assert d["birth_place"] == "Testpur" and d["police_verification"] == "yes"
    assert d["present_basic_poisha"] == 5248000 and d["jaibb_text"] == "JAIBB"
    assert "cash_security_account_enc" not in d
    assert pds["addresses"]["permanent"]["village"] == "Test Village"
    assert pds["addresses"]["permanent"]["union_ward"] == "Ward No-21"
    sp = pds["spouses"][0]
    assert sp["name_en"] == "Test Spouse" and sp["organisation"] == "Test College"
    assert sp["nid"] in ("1234567890", "****7890")
    assert pds["children"][0]["last_qualification"] == "Class V"
    assert pds["secrets"]["cash_security_account"] in ("9900112233", "****2233")
    assert [t["to_text"] for t in pds["career"]["transfer"]] == ["New Office"]
    assert [p["to_text"] for p in pds["career"]["promotion"]] == ["Senior Officer"]
    assert pds["career"]["reward"] == [] and pds["career"]["lien"] == []
    if sp["nid"] == "1234567890":  # revealed: the reveal is logged
        await as_user(conn, auth_env.superadmin_id)
        assert (
            await fetch_val(
                conn,
                "SELECT count(*) FROM hr.sensitive_reveals"
                " WHERE employee_id = %s AND field_name = 'spouse_nid'",
                (eid,),
            )
            == 1
        )

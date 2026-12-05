"""b172: the design's attendance, leave, training, medical and achievement forms - a manual
attendance entry with source and overtime; a leave account balance entry (opening, then
adjustment); a leave type without a code; a training calendar row added to this fiscal
year's calendar; training history with type and feedback; a requisition with office and
fiscal year worked out; a medical claim with only the design's fields; an achievement with
office and date worked out."""

from app.db import fetch_val
from tests.conftest import AuthEnv, as_user, make_offices
from tests.test_b35_list_search import hr_headers, make_employee
from tests.test_b49_appointments import employed

URL = "/api/v1/registers"


async def test_design_attendance(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B172")
    client = auth_env.client
    emp = await make_employee(auth_env, "B172-1", offices["branch_a"], "B172 First")
    await employed(auth_env, emp)
    hr = await hr_headers(
        auth_env,
        "b172_hr",
        {
            r: ("view", "create", "edit", "approve")
            for r in ("attendance", "leave", "training", "medical_claims", "rewards", "employee_records")
        },
    )

    r = await client.post(
        "/api/v1/attendance/corrections",
        json={
            "employee_id": str(emp),
            "att_date": "2026-11-02",
            "source": "biometric",
            "requested_in": "09:00",
            "requested_out": "18:30",
            "overtime_minutes": 90,
        },
        headers=hr,
    )
    assert r.status_code == 201, r.text
    assert r.json()["source"] == "biometric" and r.json()["overtime_minutes"] == 90 and r.json()["reason"]

    await as_user(auth_env.conn, auth_env.superadmin_id)
    earned = await fetch_val(
        auth_env.conn, "SELECT id FROM hr.leave_types WHERE has_balance ORDER BY sort_order LIMIT 1"
    )
    r = await client.post(
        f"{URL}/leave.acc",
        json={
            "employee_id": str(emp),
            "leave_type_id": str(earned),
            "balance_x100": 1500,
            "remarks": "Opening",
        },
        headers=hr,
    )
    assert r.status_code == 201, r.text
    assert float(r.json()["balance_days"]) == 15.0
    r = await client.post(
        f"{URL}/leave.acc",
        json={"employee_id": str(emp), "leave_type_id": str(earned), "balance_x100": 1200},
        headers=hr,
    )
    assert r.status_code == 201 and float(r.json()["balance_days"]) == 12.0, r.text

    r = await client.post(
        "/api/v1/leave/types",
        json={
            "name_en": "B172 Study Leave",
            "annual_quota_days": 30,
            "pay_rule": "half",
            "is_encashable": False,
        },
        headers=hr,
    )
    assert r.status_code == 201, r.text
    assert r.json()["leave_code"] == "b172_study_leave"

    course = await fetch_val(
        auth_env.conn,
        "INSERT INTO hr.training_courses (course_code, title_en, trainee_level, duration_value,"
        " duration_unit)"
        " VALUES (%s, 'Test course', 'all', 5, 'days') RETURNING id",
        ("B172-C",),
    )
    approved = await fetch_val(
        auth_env.conn,
        "SELECT status = 'approved' FROM hr.training_calendars WHERE fiscal_year ="
        " (extract(year FROM current_date)"
        " - CASE WHEN extract(month FROM current_date) < 7 THEN 1 ELSE 0 END)",
    )
    r = await client.post(
        f"{URL}/train.cal",
        json={
            "course_id": str(course),
            "trainee_level": "Officer",
            "duration_days": 5,
            "planned_batches": 2,
            "trainees_per_batch": 25,
        },
        headers=hr,
    )
    if approved:  # an approved calendar is locked
        assert r.status_code == 422 and "approved calendar" in r.text, r.text
    else:
        assert r.status_code == 201, r.text
        assert r.json()["total_trainees"] == 50 and r.json()["duration_days"] == 5

    r = await client.post(
        f"{URL}/train.hist",
        json={
            "employee_id": str(emp),
            "course_title": "B172 Course",
            "duration_text": "2 weeks",
            "training_type": "external",
            "feedback_score": 80,
        },
        headers=hr,
    )
    assert r.status_code == 201, r.text
    assert r.json()["duration_text"] == "2 weeks" and r.json()["feedback_score"] == 80

    r = await client.post(
        f"{URL}/train.rq", json={"employee_id": str(emp), "course_id": str(course)}, headers=hr
    )
    assert r.status_code == 201, r.text
    assert r.json()["office_id"] == str(offices["branch_a"]) and r.json()["fiscal_year"]

    claim_type = await fetch_val(
        auth_env.conn, "SELECT id FROM hr.medical_claim_types WHERE is_active LIMIT 1"
    )
    r = await client.post(
        f"{URL}/med.reg",
        json={
            "employee_id": str(emp),
            "claim_type_id": str(claim_type),
            "claim_date": "2026-10-10",
            "claimed_amount_poisha": 250000,
            "comments": "Design claim",
        },
        headers=hr,
    )
    assert r.status_code == 201, r.text
    claim = r.json()
    assert (
        claim["patient_kind"] == "self"
        and claim["treatment_from"] == "2026-10-10"
        and claim["fiscal_year"] == 2026
    )

    r = await client.post(f"{URL}/ach.a", json={"employee_id": str(emp), "subject": "B172 Award"}, headers=hr)
    assert r.status_code == 201, r.text
    assert r.json()["office_id"] == str(offices["branch_a"]) and r.json()["achievement_date"]

"""b166 (spec 904, GAP-04): a training batch runs end to end - open, nominate, confirm, order,
release, running, attended, completed (certificate number generated) - the training history shows
it, and the trainee gives their own feedback (fixed by migration 035)."""

from typing import Any

from app.db import fetch_val
from tests.conftest import AuthEnv, as_user, make_offices
from tests.test_b35_list_search import hr_headers
from tests.test_b73_device_push import self_user, staff

URL = "/api/v1/registers"
ALL = ("view", "create", "edit", "approve")


async def test_training_flow(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B166")
    trainee = await staff(auth_env, "B166-1", offices["branch_a"], "B166 Trainee")
    grants = {"training": ALL, "employee_records": ("view",)}
    hr = await hr_headers(auth_env, "b166_hr", grants)
    boss = await hr_headers(auth_env, "b166_boss", grants)
    await self_user(auth_env, "b166_self", trainee)
    client = auth_env.client
    await as_user(auth_env.conn, auth_env.superadmin_id)
    course = await fetch_val(
        auth_env.conn,
        "INSERT INTO hr.training_courses (course_code, title_en, trainee_level, duration_value,"
        " duration_unit)"
        " VALUES (%s, 'Test course', 'all', 5, 'days') RETURNING id",
        ("B166-C",),
    )
    institute = await fetch_val(
        auth_env.conn, "SELECT id FROM hr.training_institutes WHERE is_active LIMIT 1"
    )

    async def act(
        reg: str, rec: dict[str, Any], name: str, who: dict[str, str], **extra: Any
    ) -> dict[str, Any]:
        r = await client.post(
            f"{URL}/{reg}/{rec['id']}/{name}", json={"version": rec["version"], **extra}, headers=who
        )
        assert r.status_code == 200, f"{reg} {name}: {r.text}"
        return r.json()

    created = await client.post(
        f"{URL}/train.batch",
        json={
            "batch_code": "B166-01",
            "course_id": str(course),
            "institute_id": str(institute),
            "delivery": "in_house",
            "start_date": "2026-11-10",
            "end_date": "2026-11-12",
            "capacity": 20,
        },
        headers=hr,
    )
    assert created.status_code == 201, created.text
    batch = await act("train.batch", created.json(), "open", hr)

    nominated = await client.post(
        f"{URL}/train.batch.noms", json={"batch_id": batch["id"], "employee_id": str(trainee)}, headers=hr
    )
    assert nominated.status_code == 201, nominated.text
    nom = nominated.json()
    assert nom["status"] == "nominated" and nom["office_id"] == str(offices["branch_a"])

    nom = await act("train.batch.noms", nom, "confirm", boss)
    batch = await act("train.batch", batch, "order", boss)
    assert batch["status"] == "ordered" and batch["order_no"]
    nom = await act("train.batch.noms", nom, "release", hr, release_date="2026-11-09")
    batch = await act("train.batch", batch, "run", hr)
    nom = await act("train.batch.noms", nom, "attended", hr)
    nom = await act("train.batch.noms", nom, "complete", hr, completed_on="2026-11-12", result_text="Passed")
    assert nom["status"] == "completed" and nom["certificate_no"].startswith("TRN-2026-")

    history = await client.get(f"{URL}/train.hist", params={"f.employee.eq": str(trainee)}, headers=hr)
    assert history.json()["total"] == 1 and history.json()["items"][0]["source"] == "in_house"

    # Someone else cannot give the trainee's feedback; the trainee can (migration 035).
    others = await client.post(
        f"{URL}/train.fb",
        json={"nomination_id": nom["id"], "feedback_kind": "trainee", "rating_x100": 300},
        headers=hr,
    )
    assert others.status_code == 403, others.text
    await as_user(auth_env.conn, auth_env.superadmin_id)
    trainee_user = await fetch_val(auth_env.conn, "SELECT id FROM hr.app_users WHERE username = 'b166_self'")
    await as_user(auth_env.conn, trainee_user)
    await auth_env.conn.execute(
        "INSERT INTO hr.training_feedback (nomination_id, feedback_kind, rating_x100, comments)"
        " VALUES (%s, 'trainee', 450, 'Useful')",
        (nom["id"],),
    )
    instructor = await client.post(
        f"{URL}/train.fb",
        json={"nomination_id": nom["id"], "feedback_kind": "instructor", "rating_x100": 400},
        headers=hr,
    )
    assert instructor.status_code == 201, instructor.text
    listed = await client.get(f"{URL}/train.fb", params={"f.employee.eq": str(trainee)}, headers=hr)
    assert listed.json()["total"] == 2

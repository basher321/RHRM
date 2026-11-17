"""b33: a user saves shortcuts to menu items they can see only; field help is returned
for a screen, and only a masters editor can write it."""

from tests.conftest import SELF_SERVICE, SUPER_ADMIN, AuthEnv, user_headers


async def test_shortcuts_and_help(auth_env: AuthEnv) -> None:
    user = await user_headers(auth_env, "b33_user", "B33-User-Pass-2026", SELF_SERVICE)
    admin = await user_headers(auth_env, "b33_admin", "B33-Admin-Pass-2026", SUPER_ADMIN)
    client = auth_env.client

    saved = await client.put(
        "/api/v1/me/shortcuts", json={"items": [{"menu_code": "leave", "sort_order": 1}]}, headers=user
    )
    assert saved.status_code == 200, saved.text
    assert [s["menu_code"] for s in saved.json()] == ["leave"]

    hidden = await client.put(
        "/api/v1/me/shortcuts", json={"items": [{"menu_code": "administration"}]}, headers=user
    )
    assert hidden.status_code == 403, hidden.text

    unknown = await client.put(
        "/api/v1/me/shortcuts", json={"items": [{"menu_code": "b33_nothing"}]}, headers=user
    )
    assert unknown.status_code == 422

    relabelled = await client.put(
        "/api/v1/me/shortcuts",
        json={"items": [{"menu_code": "leave", "label_override": "My leave", "sort_order": 5}]},
        headers=user,
    )
    assert relabelled.status_code == 200
    mine = await client.get("/api/v1/me/shortcuts", headers=user)
    assert [(s["menu_code"], s["label_override"]) for s in mine.json()] == [("leave", "My leave")]
    # The admin's own list is separate.
    assert (await client.get("/api/v1/me/shortcuts", headers=admin)).json() == []

    help_body = {
        "items": [
            {"screen_code": "b33_screen", "field_name": "mobile", "help_en": "11-digit mobile number"},
            {
                "screen_code": "b33_screen",
                "field_name": "email",
                "help_en": "Office e-mail",
                "help_bn": "ই-মেইল",
            },
        ]
    }
    written = await client.put("/api/v1/admin/field-help", json=help_body, headers=admin)
    assert written.status_code == 200, written.text
    assert (await client.put("/api/v1/admin/field-help", json=help_body, headers=user)).status_code == 403

    shown = await client.get("/api/v1/field-help", params={"screen": "b33_screen"}, headers=user)
    assert shown.status_code == 200, shown.text
    assert {h["field_name"]: h["help_en"] for h in shown.json()} == {
        "email": "Office e-mail",
        "mobile": "11-digit mobile number",
    }
    assert [h["help_bn"] for h in shown.json() if h["field_name"] == "email"] == ["ই-মেইল"]

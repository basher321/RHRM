"""b19: an administrator's reset returns a temporary password once, forces a change and
ends the user's sessions; a branch admin cannot reset a user of another zone (403);
unlock clears a lock."""

from tests.conftest import SELF_SERVICE, AuthEnv, as_user, bearer, login, make_offices, make_role, make_user

PASSWORD = "B19-Target-Pass-2026"
ADMIN_PASSWORD = "B19-Admin-Pass-2026"


async def test_admin_reset_and_unlock(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B19")
    await make_role(auth_env, "b19_user_admin", {"users_roles": ("view", "create", "edit")})
    await make_user(
        auth_env,
        "b19_branch_admin",
        ADMIN_PASSWORD,
        (("b19_user_admin", "office_tree", offices["branch_a"]),),
        home_office_id=offices["branch_a"],
    )
    await make_user(
        auth_env,
        "b19_zone_admin",
        ADMIN_PASSWORD,
        (("b19_user_admin", "office_tree", offices["zone_b"]),),
        home_office_id=offices["zone_b"],
    )
    target = await make_user(
        auth_env, "b19_target", PASSWORD, SELF_SERVICE, home_office_id=offices["branch_b"]
    )
    client = auth_env.client

    target_token = (await login(client, "b19_target", PASSWORD, api=True)).json()["token"]
    branch_admin = (await login(client, "b19_branch_admin", ADMIN_PASSWORD, api=True)).json()["token"]
    zone_admin = (await login(client, "b19_zone_admin", ADMIN_PASSWORD, api=True)).json()["token"]
    reset_url = f"/api/v1/users/{target}/reset-password"
    unlock_url = f"/api/v1/users/{target}/unlock"

    # Zone A's branch admin: not allowed for a user of zone B.
    refused = await client.post(reset_url, headers=bearer(branch_admin))
    assert refused.status_code == 403, refused.text
    assert refused.json()["error"]["code"] == "forbidden"
    assert "temporary_password" not in refused.text
    assert (await client.post(unlock_url, headers=bearer(branch_admin))).status_code == 403
    # The target's session survived the refused attempt.
    assert (await client.get("/api/v1/auth/me", headers=bearer(target_token))).status_code == 200

    # A user without users_roles 'edit' is stopped by require().
    no_edit = await client.post(reset_url, headers=bearer(target_token))
    assert no_edit.status_code == 403
    assert no_edit.json()["error"]["detail"] == {"resource": "users_roles", "action": "edit"}

    # Zone B's admin may.
    reset = await client.post(reset_url, headers=bearer(zone_admin))
    assert reset.status_code == 200, reset.text
    assert reset.headers["cache-control"] == "no-store"
    temporary = reset.json()["temporary_password"]
    assert len(temporary) == 16 and temporary.isalnum()
    assert any(c.isalpha() for c in temporary) and any(c.isdigit() for c in temporary)

    # The target's sessions ended; the old password no longer works.
    assert (await client.get("/api/v1/auth/me", headers=bearer(target_token))).status_code == 401
    assert (await login(client, "b19_target", PASSWORD)).status_code == 401

    # The temporary password signs in and forces a change.
    signed_in = await login(client, "b19_target", temporary, api=True)
    assert signed_in.status_code == 200, signed_in.text
    assert signed_in.json()["must_change_password"] is True

    # A second reset gives a different password: it is never stored in plain form.
    again = await client.post(reset_url, headers=bearer(zone_admin))
    assert again.status_code == 200
    assert again.json()["temporary_password"] != temporary
    await as_user(auth_env.conn, auth_env.superadmin_id)
    cur = await auth_env.conn.execute("SELECT password_hash FROM hr.app_users WHERE id = %s", (target,))
    (stored,) = await cur.fetchone()
    assert stored.startswith("$argon2id$") and temporary not in stored

    # Unlock clears a lock.
    await auth_env.conn.execute(
        "UPDATE hr.app_users SET status = 'locked', locked_until = now() + interval '30 minutes',"
        " failed_login_count = 5 WHERE id = %s",
        (target,),
    )
    unlocked = await client.post(unlock_url, headers=bearer(zone_admin))
    assert unlocked.status_code == 204, unlocked.text
    await as_user(auth_env.conn, auth_env.superadmin_id)
    cur = await auth_env.conn.execute(
        "SELECT status, failed_login_count, locked_until FROM hr.app_users WHERE id = %s", (target,)
    )
    assert await cur.fetchone() == ("active", 0, None)

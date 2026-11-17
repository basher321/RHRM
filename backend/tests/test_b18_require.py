"""b18: a route guarded by require('leave', 'approve') gives 403 forbidden (naming the
resource and action) to a branch manager without approve and 200 to the seeded
branch_manager role, which has it."""

from fastapi import Depends, FastAPI

from app.security.deps import AuthContext, require
from tests.conftest import AuthEnv, bearer, login, make_offices, make_role, make_user

PASSWORD = "B18-Require-Pass-2026"
ROUTE = "/api/v1/_test/leave-approve"


def _add_guarded_route(app: FastAPI) -> None:
    async def approve(auth: AuthContext = Depends(require("leave", "approve"))) -> dict[str, str]:  # noqa: B008
        return {"user_id": str(auth.user_id)}

    app.add_api_route(ROUTE, approve, methods=["GET"])


async def test_require_permission(auth_env: AuthEnv) -> None:
    _add_guarded_route(auth_env.app)
    offices = await make_offices(auth_env, "B18")
    await make_role(auth_env, "b18_bm_no_approve", {"leave": ("view", "create")})
    await make_user(
        auth_env,
        "b18_without",
        PASSWORD,
        (("b18_bm_no_approve", "office_tree", offices["branch_a"]),),
        home_office_id=offices["branch_a"],
    )
    await make_user(
        auth_env,
        "b18_with",
        PASSWORD,
        (("branch_manager", "office_tree", offices["branch_a"]),),
        home_office_id=offices["branch_a"],
    )
    client = auth_env.client

    without = (await login(client, "b18_without", PASSWORD, api=True)).json()["token"]
    refused = await client.get(ROUTE, headers=bearer(without))
    assert refused.status_code == 403, refused.text
    error = refused.json()["error"]
    assert error["code"] == "forbidden"
    assert error["detail"] == {"resource": "leave", "action": "approve"}

    with_approve = (await login(client, "b18_with", PASSWORD, api=True)).json()["token"]
    allowed = await client.get(ROUTE, headers=bearer(with_approve))
    assert allowed.status_code == 200, allowed.text

    assert (await client.get(ROUTE)).status_code == 401

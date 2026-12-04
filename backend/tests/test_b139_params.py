"""b139: a wrong parameter type gives 422 naming the parameter; so do an unknown parameter,
a missing required one, a reversed date range and an unsupported format."""

from tests.conftest import AuthEnv
from tests.test_b35_list_search import hr_headers
from tests.test_b137_catalogue import BLOOD, RUN


async def test_params(auth_env: AuthEnv) -> None:
    headers = await hr_headers(auth_env, "b139_rep", {"employee_records": ("view",), "transfers": ("view",)})
    client = auth_env.client

    async def bad(code: str, params: dict[str, object], name: str, fmt: str = "screen") -> None:
        r = await client.post(RUN.format(code=code), json={"params": params, "format": fmt}, headers=headers)
        assert r.status_code == 422, r.text
        assert r.json()["error"]["detail"]["parameter"] == name

    await bad(BLOOD, {"office": "not-an-id"}, "office")
    await bad(BLOOD, {"colour": "red"}, "colour")
    await bad("r25t13", {}, "period")  # joining list: date range required
    await bad("r25t13", {"period": {"from": "2026-02-01", "to": "2026-01-01"}}, "period")
    await bad("r25t13", {"period": {"from": "2026-13-01", "to": "2026-14-01"}}, "period")

    r = await client.post(RUN.format(code=BLOOD), json={"params": {}, "format": "pptx"}, headers=headers)
    assert r.status_code == 422

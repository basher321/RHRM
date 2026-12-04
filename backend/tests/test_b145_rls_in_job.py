"""b145: a zone user's background run contains only the zone's rows (the job runs as the
requesting user)."""

from tests.conftest import AuthEnv
from tests.test_b35_list_search import hr_headers
from tests.test_b137_catalogue import file_of, queue_file, report_env


async def test_rls_in_job(auth_env: AuthEnv) -> None:
    offices, _ = await report_env(auth_env, "B145")
    zone = await hr_headers(
        auth_env, "b145_zone", {"employee_records": ("view",)}, scope=("office_tree", offices["zone_a"])
    )
    content = await file_of(auth_env, zone, await queue_file(auth_env, zone, "csv", {}))
    text = content.decode("utf-8-sig")
    assert "B145-1" in text and "B145-2" not in text

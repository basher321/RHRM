"""b143: HTML is self-contained (no external URLs; font embedded) with the stamp at top and
bottom; CSV starts with a BOM and the stamp line."""

import re

from tests.conftest import AuthEnv
from tests.test_b137_catalogue import file_of, queue_file, report_env


async def test_html_csv(auth_env: AuthEnv) -> None:
    offices, headers = await report_env(auth_env, "B143")
    params = {"office": str(offices["division"])}

    html = (await file_of(auth_env, headers, await queue_file(auth_env, headers, "html", params))).decode(
        "utf-8"
    )
    assert not re.search(r"""(src|href)\s*=\s*["']?https?://""", html)
    assert "url(http" not in html and "data:font/ttf;base64," in html
    assert html.count("Printed by b143_rep") == 2
    assert "আলম" in html

    content = await file_of(auth_env, headers, await queue_file(auth_env, headers, "csv", params))
    assert content.startswith(b"\xef\xbb\xbf")
    lines = content.decode("utf-8-sig").splitlines()
    assert lines[0].startswith("Printed by b143_rep")
    assert lines[1].startswith("Sl.,") and len(lines) == 4

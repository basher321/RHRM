"""b141: a PDF of a report with a Bengali name has that name as text (the bundled Noto
Sans Bengali font; no internet needed)."""

from tests.conftest import AuthEnv
from tests.test_b137_catalogue import file_of, queue_file, report_env
from tests.test_b140_pdf import pdf_text


async def test_bengali(auth_env: AuthEnv) -> None:
    offices, headers = await report_env(auth_env, "B141")
    run_id = await queue_file(auth_env, headers, "pdf", {"office": str(offices["zone_a"])})
    text = pdf_text(await file_of(auth_env, headers, run_id))
    assert "আলম" in text
    assert "রাজশাহী" in text  # Bengali bank name in the letterhead

"""b140: a PDF run becomes 'done'; the file starts with %PDF and its text has the operator
username, a Dhaka date and time and 'Page 1 of'."""

import io
import re

from pypdf import PdfReader

from tests.conftest import AuthEnv
from tests.test_b137_catalogue import file_of, queue_file, report_env


def pdf_text(content: bytes) -> str:
    """The PDF's text with runs of white space made single (Chromium spaces words widely)."""
    text = "\n".join(p.extract_text() or "" for p in PdfReader(io.BytesIO(content)).pages)
    return " ".join(text.split())


async def test_pdf(auth_env: AuthEnv) -> None:
    offices, headers = await report_env(auth_env, "B140")
    run_id = await queue_file(auth_env, headers, "pdf", {"office": str(offices["division"])})
    content = await file_of(auth_env, headers, run_id)
    assert content.startswith(b"%PDF")
    text = pdf_text(content)
    assert "b140_rep" in text
    assert re.search(r"\d{2}-[A-Z][a-z]{2}-\d{4} \d{2}:\d{2}", text)
    assert "Page 1 of" in text
    assert "Rajshahi Krishi Unnayan Bank" in text and "B140 Second" in text

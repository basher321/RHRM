"""b142: XLSX has a frozen header and the stamp, and money as numbers with 2 decimals;
DOCX has the stamp and page fields in the footer."""

import io
from decimal import Decimal

from docx import Document
from openpyxl import load_workbook

from app.reporting.render_xlsx import MONEY_FORMAT, to_xlsx
from app.reporting.stamp import Letterhead, ReportData, Stamp
from tests.conftest import AuthEnv
from tests.test_b137_catalogue import file_of, queue_file, report_env


async def test_xlsx_docx(auth_env: AuthEnv) -> None:
    offices, headers = await report_env(auth_env, "B142")
    params = {"office": str(offices["division"])}

    content = await file_of(auth_env, headers, await queue_file(auth_env, headers, "xlsx", params))
    ws = load_workbook(io.BytesIO(content)).active
    assert ws.freeze_panes is not None
    header_row = int(ws.freeze_panes[1:]) - 1
    assert ws.cell(row=header_row, column=1).value == "Sl." and ws.cell(row=header_row, column=1).font.b
    values = [str(c.value) for row in ws.iter_rows() for c in row if c.value is not None]
    assert any(v.startswith("Printed by b142_rep") for v in values)
    assert "Printed by b142_rep" in ws.oddFooter.left.text

    content = await file_of(auth_env, headers, await queue_file(auth_env, headers, "docx", params))
    doc = Document(io.BytesIO(content))
    footer = doc.sections[0].footer.paragraphs[0]
    assert "Printed by b142_rep" in footer.text
    assert "PAGE" in footer._p.xml and "NUMPAGES" in footer._p.xml  # noqa: SLF001

    # Money columns: numbers in taka with 2 decimals, converted exactly from poisha.
    data = ReportData(
        "Money",
        Letterhead("Bank", "", "", ""),
        Stamp("u", "U", "24-Nov-2026 10:00", "X"),
        [("name_en", "Name"), ("net_poisha", "Net")],
        [{"name_en": "A", "net_poisha": 123456789}],
    )
    ws = load_workbook(io.BytesIO(to_xlsx(data))).active
    cell = next(
        c
        for row in ws.iter_rows()
        for c in row
        if isinstance(c.value, int | float | Decimal) and c.column == 3
    )
    assert Decimal(str(cell.value)) == Decimal("1234567.89") and cell.number_format == MONEY_FORMAT

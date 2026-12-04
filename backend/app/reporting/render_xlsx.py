"""Excel output (spec 41 C): title rows, bold frozen header, money as numbers in taka with
2 decimals (exact conversion from poisha), the stamp in the page header / footer and in a
final row."""

import datetime as dt
import io
from decimal import Decimal
from typing import Any

from openpyxl import Workbook
from openpyxl.styles import Font
from openpyxl.utils import get_column_letter

from app.reporting.stamp import ReportData, cell_text, is_money, taka

MONEY_FORMAT = "#,##0.00"


def _value(name: str, v: Any) -> Any:
    if v is None:
        return None
    if is_money(name) and isinstance(v, int | Decimal) and not isinstance(v, bool):
        return taka(v)
    if isinstance(v, bool | int | float | Decimal):
        return v
    if isinstance(v, dt.datetime):
        return v.replace(tzinfo=None)
    if isinstance(v, dt.date):
        return v
    return cell_text(name, v)


def to_xlsx(data: ReportData) -> bytes:
    wb = Workbook()
    ws = wb.active
    ws.title = "Report"
    ws.append([data.letterhead.name_en])
    ws["A1"].font = Font(bold=True, size=13)
    if data.letterhead.name_bn:
        ws.append([data.letterhead.name_bn])
    ws.append([data.title])
    ws.cell(row=ws.max_row, column=1).font = Font(bold=True, size=12)
    if data.param_text():
        ws.append([data.param_text()])
    ws.append([data.stamp.text()])
    ws.append([""])
    ws.append(["Sl.", *[label for _, label in data.columns]])
    header_row = ws.max_row
    for cell in ws[header_row]:
        cell.font = Font(bold=True)
    ws.freeze_panes = ws.cell(row=header_row + 1, column=1)
    money_cols = [i + 2 for i, (n, _) in enumerate(data.columns) if is_money(n)]
    for i, r in enumerate(data.rows, start=1):
        ws.append([i, *[_value(n, r.get(n)) for n, _ in data.columns]])
        for c in money_cols:
            ws.cell(row=ws.max_row, column=c).number_format = MONEY_FORMAT
    ws.append([""])
    ws.append([f"{data.stamp.text()}. {len(data.rows)} record(s). End of report."])
    for i in range(1, len(data.columns) + 2):
        ws.column_dimensions[get_column_letter(i)].width = 6 if i == 1 else 18
    ws.oddHeader.center.text = data.title
    ws.oddFooter.left.text = data.stamp.text()
    ws.oddFooter.right.text = "Page &P of &N"
    ws.print_title_rows = f"{header_row}:{header_row}"
    out = io.BytesIO()
    wb.save(out)
    return out.getvalue()

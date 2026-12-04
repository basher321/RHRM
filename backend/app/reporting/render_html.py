"""HTML output (spec 41 C): the Jinja2 templates in app/report_templates, self-contained -
the Bengali font and the logo are embedded as data URLs, so the page needs no internet and
no other file. The same HTML is printed to PDF by render_pdf."""

import base64
from functools import cache
from pathlib import Path
from typing import Any

from jinja2 import Environment, FileSystemLoader, select_autoescape

from app.reporting.stamp import ReportData, cell_text, is_money

APP_DIR = Path(__file__).resolve().parents[1]
TEMPLATE_DIR = APP_DIR / "report_templates"
FONT_DIR = APP_DIR / "fonts"

_ENV = Environment(
    loader=FileSystemLoader(str(TEMPLATE_DIR)),
    autoescape=select_autoescape(["html"]),
    trim_blocks=True,
    lstrip_blocks=True,
)


@cache
def font_css() -> str:
    """@font-face rules with the bundled Noto Sans Bengali as data URLs."""
    rules = []
    for weight, name in ((400, "NotoSansBengali-Regular.ttf"), (700, "NotoSansBengali-Bold.ttf")):
        path = FONT_DIR / name
        if not path.exists():
            continue
        data = base64.b64encode(path.read_bytes()).decode("ascii")
        rules.append(
            f"@font-face {{ font-family: 'Noto Sans Bengali'; font-weight: {weight}; "
            f"src: url(data:font/ttf;base64,{data}) format('truetype'); }}"
        )
    return "\n".join(rules)


def logo_data(logo_path: Path | None) -> str:
    if logo_path is None or not logo_path.exists():
        return ""
    head = logo_path.read_bytes()
    mime = "image/png" if head[:4] == b"\x89PNG" else "image/jpeg"
    return f"data:{mime};base64," + base64.b64encode(head).decode("ascii")


def _context(data: ReportData, show_stamp: bool, logo: str, landscape: bool) -> dict[str, Any]:
    return {
        "title": data.title,
        "letterhead": data.letterhead,
        "param_text": data.param_text(),
        "stamp_text": data.stamp.text(),
        "show_stamp": show_stamp,
        "font_css": font_css(),
        "logo_data": logo,
        "landscape": landscape,
        "images": data.images,
        "seal_category": "Report",
    }


def seal_category(template_code: str) -> str:
    """The Company Profile seal category of a letter template."""
    if template_code == "payslip":
        return "Payslip"
    if template_code.endswith("_certificate"):
        return "Certificate"
    if template_code.endswith("_order"):
        return "Order"
    return "Letter"


def table_html(data: ReportData, *, show_stamp: bool, logo: str = "", landscape: bool = False) -> str:
    columns = [{"name": n, "label": label, "money": is_money(n)} for n, label in data.columns]
    rows = [{n: cell_text(n, r.get(n)) for n, _ in data.columns} for r in data.rows]
    return _ENV.get_template("table.html").render(
        **_context(data, show_stamp, logo, landscape), columns=columns, rows=rows
    )


def letter_html(
    template_code: str, data: ReportData, row: dict[str, Any], *, show_stamp: bool, logo: str = ""
) -> str:
    shown = {k: cell_text(k, v) for k, v in row.items()}
    lines = [
        {
            "name_en": x.get("name_en"),
            "kind": x.get("kind"),
            "amount": cell_text("amount_poisha", x.get("amount_poisha")),
        }
        for x in (row.get("lines") or [])
        if isinstance(x, dict)
    ]
    return _ENV.get_template(f"letters/{template_code}.html").render(
        **{**_context(data, show_stamp, logo, False), "seal_category": seal_category(template_code)},
        r=shown,
        raw=row,
        lines=lines,
    )


def html_file(html: str) -> bytes:
    return html.encode("utf-8")

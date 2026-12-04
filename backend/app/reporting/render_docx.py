"""Word output (spec 41 C): letterhead, title, a table with a header row, and the stamp with
'Page x of y' fields in the footer of every page. Letters are written as paragraphs."""

import io
import re
from html import unescape
from typing import Any

from docx import Document
from docx.enum.section import WD_ORIENT
from docx.oxml import OxmlElement
from docx.oxml.ns import qn
from docx.shared import Mm, Pt

from app.reporting.stamp import ReportData, cell_text

BENGALI_FONT = "Noto Sans Bengali"


def _field(paragraph: Any, code: str) -> None:
    """A Word field (PAGE / NUMPAGES) in the paragraph."""
    run = paragraph.add_run()
    for kind, text in (("begin", None), (None, code), ("end", None)):
        if kind:
            el = OxmlElement("w:fldChar")
            el.set(qn("w:fldCharType"), kind)
        else:
            el = OxmlElement("w:instrText")
            el.set(qn("xml:space"), "preserve")
            el.text = text
        run._r.append(el)  # noqa: SLF001 - python-docx has no field API


def _document(data: ReportData, landscape: bool) -> Any:
    doc = Document()
    style = doc.styles["Normal"]
    style.font.name = BENGALI_FONT
    style.font.size = Pt(9.5)
    style.element.rPr.rFonts.set(qn("w:cs"), BENGALI_FONT)
    section = doc.sections[0]
    section.page_width, section.page_height = Mm(210), Mm(297)
    if landscape:
        section.orientation = WD_ORIENT.LANDSCAPE
        section.page_width, section.page_height = section.page_height, section.page_width
    for m in ("left_margin", "right_margin", "top_margin", "bottom_margin"):
        setattr(section, m, Mm(12))
    footer = section.footer.paragraphs[0]
    footer.text = data.stamp.text() + "    Page "
    _field(footer, "PAGE")
    footer.add_run(" of ")
    _field(footer, "NUMPAGES")
    for r in footer.runs:
        r.font.size = Pt(7.5)
    head = doc.add_paragraph()
    run = head.add_run(data.letterhead.name_en)
    run.bold = True
    run.font.size = Pt(14)
    if data.letterhead.name_bn:
        doc.add_paragraph(data.letterhead.name_bn)
    for line in data.letterhead.lines:
        doc.add_paragraph(line)
    title = doc.add_paragraph()
    tr = title.add_run(data.title)
    tr.bold = True
    tr.font.size = Pt(12)
    if data.param_text():
        doc.add_paragraph(data.param_text())
    return doc


def to_docx(data: ReportData) -> bytes:
    landscape = len(data.columns) > 8
    doc = _document(data, landscape)
    table = doc.add_table(rows=1, cols=len(data.columns) + 1)
    table.style = "Table Grid"
    hdr = table.rows[0].cells
    for i, label in enumerate(["Sl.", *[label for _, label in data.columns]]):
        hdr[i].text = label
        for p in hdr[i].paragraphs:
            for r in p.runs:
                r.bold = True
    for n, row in enumerate(data.rows, start=1):
        cells = table.add_row().cells
        cells[0].text = str(n)
        for i, (name, _) in enumerate(data.columns, start=1):
            cells[i].text = cell_text(name, row.get(name))
    doc.add_paragraph(f"{len(data.rows)} record(s). End of report.")
    out = io.BytesIO()
    doc.save(out)
    return out.getvalue()


def letter_docx(data: ReportData, html_body: str) -> bytes:
    """A letter as paragraphs: the letter's HTML body without tags, one paragraph per block."""
    doc = _document(data, False)
    body = re.sub(r"(?is)<(style|head).*?</\1>", "", html_body)
    body = body.split('<div class="letter">', 1)[-1]
    blocks = re.split(r"(?i)</p>|<br\s*/?>|</tr>|</div>", body)
    for block in blocks:
        text = unescape(re.sub(r"<[^>]+>", " ", block))
        text = re.sub(r"\s+", " ", text).strip()
        if text and not text.startswith("Printed by"):
            doc.add_paragraph(text)
    out = io.BytesIO()
    doc.save(out)
    return out.getvalue()

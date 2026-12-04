"""b169: the letterhead of report files and letters comes from the Company Profile: the
dept line and contact line are printed, the first active signature of a line is used
(image, name, position), and seals appear on the kinds of document ticked for them."""

from app.reporting import render_html
from app.reporting.stamp import ReportData, Stamp, letterhead
from tests.conftest import AuthEnv, as_user

DATA_URL = "data:image/png;base64,AAAA"


async def test_report_letterhead(auth_env: AuthEnv) -> None:
    conn = auth_env.conn
    await as_user(conn, auth_env.superadmin_id)
    await conn.execute(
        "UPDATE hr.company_profile SET dept_line = 'B169 HR Division', phone = '01700',"
        " email = 'hr@b169.test',"
        " watermark = true WHERE id = 1"
    )
    await conn.execute(
        "UPDATE hr.company_signatures SET is_active = false WHERE is_active;"
        " UPDATE hr.company_seals SET is_active = false WHERE is_active"
    )
    await conn.execute(
        "INSERT INTO hr.company_signatures (position_en, person_name, storage_key, mime, slots, sort_order)"
        " VALUES ('Manager', 'B169 First', 'k/first', 'image/png', ARRAY['Prepared by'], 1),"
        "        ('General Manager', 'B169 Second', 'k/second', 'image/png',"
        "         ARRAY['Prepared by', 'Authorized signatory'], 2)"
    )
    await conn.execute(
        "INSERT INTO hr.company_seals (name_en, storage_key, mime, categories)"
        " VALUES ('B169 Order Seal', 'k/seal', 'image/png', ARRAY['Order'])"
    )

    head = await letterhead(conn)
    assert "B169 HR Division" in head.lines
    assert "Tel: 01700 · hr@b169.test" in head.lines
    assert head.signatures["Prepared by"].person_name == "B169 First"
    assert head.signatures["Authorized signatory"].person_name == "B169 Second"

    stamp = Stamp("tester", "Tester", "24-Nov-2026 10:00", "ABCD1234")
    data = ReportData("Transfer order", head, stamp, [], [], {}, {"k/first": DATA_URL, "k/seal": DATA_URL})
    html = render_html.letter_html("transfer_order", data, {}, show_stamp=False, logo=DATA_URL)
    assert "B169 HR Division" in html and "B169 First" in html and "B169 Second" in html
    assert "General Manager" in html and "B169 Order Seal" in html
    assert 'class="wm"' in html

    report = render_html.table_html(data, show_stamp=False, logo=DATA_URL)
    assert "B169 HR Division" in report and "B169 Order Seal" not in report

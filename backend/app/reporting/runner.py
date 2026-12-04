"""Report data and the background report runner (spec 41 B, D).

Catalogued reports read their view or function with the parameters mapped to the source's
columns or arguments. Screen pages run in the request. Files are queued
(hr.queue_report_run) and produced by an in-process runner: at most report_workers jobs at
once; each job works in its own transaction as the requesting user, so row-level security
applies exactly as for that user; the file goes to <file store>/reports/<yyyy>/<mm>/<run>.<ext>
and the run is marked done (or failed with a short message, never SQL).
"""

import asyncio
import contextlib
import csv
import datetime as dt
import io
import logging
import re
import uuid
from collections.abc import AsyncIterator, Mapping
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from psycopg import AsyncConnection, sql
from psycopg.rows import dict_row
from psycopg.types.json import Jsonb

from app.context import RequestContext
from app.db import Database, fetch_all, fetch_one, fetch_val
from app.errors import AppError
from app.files import path_for
from app.reporting import letters as letter_src
from app.reporting import mailer, render_docx, render_html, render_pdf, render_xlsx
from app.reporting.stamp import ReportData, Stamp, cell_text, label_of, letterhead, run_no, visible_columns

log = logging.getLogger("rakub.reports")

FILE_FORMATS = ("pdf", "xlsx", "docx", "html", "csv")
MIME = {
    "pdf": "application/pdf",
    "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
    "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    "html": "text/html; charset=utf-8",
    "csv": "text/csv; charset=utf-8",
}
PARAM_TYPES = ("date", "date_range", "office", "fiscal_year", "month", "employee", "text")
_VIEW = re.compile(r"^hr\.([a-z_][a-z0-9_]*)$")
_FUNC = re.compile(r"^hr\.([a-z_][a-z0-9_]*)\(([a-z0-9_, ]*)\)$")
_ARG_TYPES = {"date", "integer", "smallint", "uuid", "text", "jsonb", "boolean", "bigint"}
DATE_COLUMNS = (
    "work_date",
    "punch_date",
    "event_date",
    "entry_date",
    "order_date",
    "issue_date",
    "joining_date",
    "date",
    "period_end",
    "start_date",
)


# --- Parameters ----------------------------------------------------------------------------


def _bad(name: str, why: str) -> AppError:
    return AppError(422, "invalid_parameter", f"Parameter '{name}' {why}.", {"parameter": name})


def _date(name: str, v: Any) -> str:
    try:
        return dt.date.fromisoformat(str(v)).isoformat()
    except ValueError:
        raise _bad(name, "must be a date (YYYY-MM-DD)") from None


def _uuid(name: str, v: Any) -> str:
    try:
        return str(uuid.UUID(str(v)))
    except ValueError:
        raise _bad(name, "must be an id") from None


def validate_params(spec: list[dict[str, Any]], given: Mapping[str, Any]) -> dict[str, Any]:
    """The catalogue's parameters, checked by type; unknown names are refused."""
    known = {p["name"] for p in spec}
    extra = sorted(set(given) - known)
    if extra:
        raise _bad(extra[0], "is not a parameter of this report")
    out: dict[str, Any] = {}
    for p in spec:
        name, kind = p["name"], p["type"]
        v = given.get(name)
        if v in (None, "", {}):
            if p.get("required"):
                raise _bad(name, "is required")
            out[name] = None
            continue
        if kind == "date":
            out[name] = _date(name, v)
        elif kind == "date_range":
            if not isinstance(v, Mapping) or not v.get("from") or not v.get("to"):
                raise _bad(name, "must be {from, to}")
            a, b = _date(name, v["from"]), _date(name, v["to"])
            if a > b:
                raise _bad(name, "must end on or after its start")
            out[name] = {"from": a, "to": b}
        elif kind in ("office", "employee"):
            out[name] = _uuid(name, v)
        elif kind == "fiscal_year":
            if (
                isinstance(v, bool)
                or not isinstance(v, int | str)
                or not str(v).isdigit()
                or not 2000 <= int(v) <= 2200
            ):
                raise _bad(name, "must be a fiscal year such as 2025")
            out[name] = int(v)
        elif kind == "month":
            if not isinstance(v, str) or not re.fullmatch(r"\d{4}-(0[1-9]|1[0-2])", v):
                raise _bad(name, "must be a month (YYYY-MM)")
            out[name] = v
        else:
            if not isinstance(v, str) or len(v) > 200:
                raise _bad(name, "must be text up to 200 characters")
            out[name] = v
    return out


# --- Catalogued report data ----------------------------------------------------------------


async def catalogue_row(conn: AsyncConnection[Any], code: str) -> dict[str, Any]:
    row = await fetch_one(conn, "SELECT * FROM hr.report_catalogue WHERE report_code = %s", (code,))
    if row is None or not row["is_active"]:
        raise AppError(404, "not_found", f"Unknown report '{code}'.")
    if not await fetch_val(conn, "SELECT hr.can_run_report(%s)", (code,)):
        raise AppError(
            403, "forbidden", f"You may not run report '{code}'.", {"resource": row["resource_code"]}
        )
    return row


async def _view_columns(conn: AsyncConnection[Any], view: str) -> dict[str, str]:
    rows = await fetch_all(
        conn,
        "SELECT column_name, data_type FROM information_schema.columns WHERE table_schema = 'hr'"
        " AND table_name = %s ORDER BY ordinal_position",
        (view,),
    )
    return {r["column_name"]: r["data_type"] for r in rows}


async def _source_query(
    conn: AsyncConnection[Any], cat: Mapping[str, Any], params: Mapping[str, Any]
) -> tuple[sql.Composable, list[Any]]:
    src = str(cat["source_object"])
    spec = list(cat["parameters"] or [])
    m = _VIEW.match(src)
    if cat["source_kind"] == "view" and m:
        cols = await _view_columns(conn, m.group(1))
        conds: list[sql.Composable] = []
        args: list[Any] = []
        for p in spec:
            v = params.get(p["name"])
            if v is None:
                continue
            kind = p["type"]
            if kind == "office":
                col = next(
                    (c for c in ("office_id", "current_office_id", "posting_office_id") if c in cols), None
                )
                if col:
                    conds.append(
                        sql.SQL("({c} = %s OR {c} IN (SELECT hr.office_descendants(%s)))").format(
                            c=sql.Identifier(col)
                        )
                    )
                    args += [v, v]
            elif kind == "employee" and "employee_id" in cols:
                conds.append(sql.SQL("employee_id = %s"))
                args.append(v)
            elif kind == "fiscal_year" and "fiscal_year" in cols:
                conds.append(sql.SQL("fiscal_year = %s"))
                args.append(v)
            elif kind == "month":
                if "period_key" in cols:
                    conds.append(sql.SQL("period_key = %s"))
                    args.append(v)
                elif "year" in cols and "month" in cols:
                    conds.append(sql.SQL("year = %s AND month = %s"))
                    args += [int(v[:4]), int(v[5:])]
            elif kind == "date_range":
                col = next((c for c in DATE_COLUMNS if cols.get(c) == "date"), None)
                if col:
                    conds.append(sql.SQL("{c} BETWEEN %s AND %s").format(c=sql.Identifier(col)))
                    args += [v["from"], v["to"]]
        query: sql.Composable = sql.SQL("SELECT * FROM {v}").format(v=sql.Identifier("hr", m.group(1)))
        if conds:
            query = query + sql.SQL(" WHERE ") + sql.SQL(" AND ").join(conds)
        return query, args
    f = _FUNC.match(src)
    if cat["source_kind"] == "function" and f:
        types = [t.strip() for t in f.group(2).split(",") if t.strip()]
        if any(t not in _ARG_TYPES for t in types):
            raise AppError(500, "bad_report", "The report source has an unsupported argument type.")
        values: list[Any] = []
        for p in spec:
            v = params.get(p["name"])
            if p["type"] == "date_range":
                values += [v["from"], v["to"]] if v else [None, None]
            elif p["type"] == "month" and v:
                values.append(f"{v}-01")
            else:
                values.append(v)
        values = values[: len(types)]
        while values and values[-1] is None:
            values.pop()
        placeholders = sql.SQL(", ").join(
            sql.SQL("%s::{t}").format(t=sql.SQL(types[i]))
            for i in range(len(values))  # types are checked above
        )
        query = sql.SQL("SELECT * FROM {fn}({a})").format(fn=sql.Identifier("hr", f.group(1)), a=placeholders)
        return query, values
    raise AppError(
        422, "not_runnable", "This report is run from its own screen (for example the ad-hoc builder)."
    )


async def report_rows(
    conn: AsyncConnection[Any], cat: Mapping[str, Any], params: Mapping[str, Any], limit: int, offset: int = 0
) -> tuple[list[str], list[dict[str, Any]]]:
    query, args = await _source_query(conn, cat, params)
    query = sql.SQL("SELECT * FROM ({q}) src LIMIT %s OFFSET %s").format(q=query)
    async with conn.cursor(row_factory=dict_row) as cur:
        await cur.execute(query, [*args, limit, offset])
        names = [d.name for d in cur.description or []]
        rows = await cur.fetchall()
    return visible_columns(names), [dict(r) for r in rows]


async def report_count(conn: AsyncConnection[Any], cat: Mapping[str, Any], params: Mapping[str, Any]) -> int:
    query, args = await _source_query(conn, cat, params)
    async with conn.cursor() as cur:
        await cur.execute(sql.SQL("SELECT count(*) FROM ({q}) src").format(q=query), args)
        row = await cur.fetchone()
    return int(row[0]) if row else 0


def columns_with_labels(names: list[str], labels: Mapping[str, Any] | None) -> list[tuple[str, str]]:
    return [(n, label_of(n, dict(labels or {}))) for n in names]


# --- Stamp -------------------------------------------------------------------------------------


async def stamp_for(conn: AsyncConnection[Any], run_id: Any) -> Stamp:
    row = await fetch_one(
        conn,
        "SELECT u.username, u.display_name, to_char(r.run_at AT TIME ZONE"
        " 'Asia/Dhaka', 'DD-Mon-YYYY HH24:MI') AS at"
        " FROM hr.report_runs r JOIN hr.app_users u ON u.id = r.user_id WHERE r.id = %s",
        (run_id,),
    )
    if row is None:
        raise AppError(404, "not_found", "The report run was not found.")
    return Stamp(row["username"], row["display_name"], row["at"], run_no(run_id))


# --- Rendering -----------------------------------------------------------------------------------


def to_csv(data: ReportData) -> bytes:
    buf = io.StringIO()
    buf.write(data.stamp.text() + "\r\n")
    w = csv.writer(buf, lineterminator="\r\n")
    w.writerow(["Sl.", *[label for _, label in data.columns]])
    for i, r in enumerate(data.rows, start=1):
        w.writerow([i, *[cell_text(n, r.get(n)) for n, _ in data.columns]])
    return buf.getvalue().encode("utf-8-sig")


async def render(data: ReportData, fmt: str, logo: str = "") -> bytes:
    landscape = len(data.columns) > 8
    if fmt == "pdf":
        html = render_html.table_html(data, show_stamp=False, logo=logo, landscape=landscape)
        return await render_pdf.html_to_pdf(html, data.stamp.text(), landscape=landscape)
    if fmt == "html":
        return render_html.html_file(
            render_html.table_html(data, show_stamp=True, logo=logo, landscape=landscape)
        )
    if fmt == "xlsx":
        return await asyncio.to_thread(render_xlsx.to_xlsx, data)
    if fmt == "docx":
        return await asyncio.to_thread(render_docx.to_docx, data)
    if fmt == "csv":
        return to_csv(data)
    raise AppError(422, "invalid_format", f"Unknown format '{fmt}'.")


async def render_letter(code: str, data: ReportData, row: dict[str, Any], fmt: str, logo: str = "") -> bytes:
    if fmt == "pdf":
        html = render_html.letter_html(code, data, row, show_stamp=False, logo=logo)
        return await render_pdf.html_to_pdf(html, data.stamp.text())
    if fmt == "docx":
        html = render_html.letter_html(code, data, row, show_stamp=False, logo=logo)
        return await asyncio.to_thread(render_docx.letter_docx, data, html)
    raise AppError(422, "invalid_format", "A letter is produced as pdf or docx.")


# --- Jobs ----------------------------------------------------------------------------------------


@dataclass
class Job:
    run_id: uuid.UUID
    user_id: uuid.UUID
    fmt: str
    title: str
    kind: str  # report | adhoc | saved | letter
    params: dict[str, Any] = field(default_factory=dict)
    report_code: str | None = None
    dataset_code: str | None = None
    definition: Any = None
    saved_id: Any = None
    template_code: str | None = None
    record_id: Any = None
    fiscal_year: int | None = None
    email_to: list[str] = field(default_factory=list)


@dataclass
class Produced:
    content: bytes
    file_name: str


class ReportRunner:
    """In-process background runner. In tests (`hold = True`) submitted jobs wait for
    drain(), and database sections run one at a time on the shared test connection."""

    def __init__(self, get_db: Any, settings: Any, store_root: Path | None) -> None:
        self._get_db = get_db
        self.settings = settings
        self.store_root = store_root
        self.sem = asyncio.Semaphore(settings.report_workers)
        self.hold = False
        self.serial = asyncio.Lock()
        self.pending: list[Job] = []
        self.tasks: set[asyncio.Task[None]] = set()
        self.active = 0
        self.peak = 0

    # Database sections -------------------------------------------------------------------

    @contextlib.asynccontextmanager
    async def _tx(self, user_id: uuid.UUID, run_id: Any) -> AsyncIterator[AsyncConnection[Any]]:
        db: Database = self._get_db()
        ctx = RequestContext(
            request_id=str(uuid.uuid4()),
            user_id=user_id,
            client_ip="report-runner",
            started_at=dt.datetime.now(dt.UTC),
        )
        lock = self.serial if self.hold else contextlib.nullcontext()
        async with lock, db.transaction(ctx) as conn:  # type: ignore[attr-defined]
            yield conn

    async def startup(self) -> None:
        """Runs left queued or running for more than 30 minutes failed ('interrupted')."""
        db: Database = self._get_db()
        ctx = RequestContext(
            request_id=str(uuid.uuid4()),
            user_id=None,
            client_ip="report-runner",
            started_at=dt.datetime.now(dt.UTC),
        )
        try:
            async with db.transaction(ctx) as conn:
                n = await fetch_val(conn, "SELECT hr.fail_interrupted_report_runs()")
            if n:
                log.info("report runs marked interrupted", extra={"count": n})
        except Exception:  # noqa: BLE001 - a start-up cleanup must never stop the service
            log.warning("could not mark interrupted report runs")

    # Scheduling -------------------------------------------------------------------------------

    def submit(self, job: Job) -> None:
        if self.hold:
            self.pending.append(job)
            return
        self._start(job)

    def _start(self, job: Job) -> None:
        task = asyncio.create_task(self._run(job))
        self.tasks.add(task)
        task.add_done_callback(self.tasks.discard)

    async def drain(self) -> None:
        """Starts the held jobs and waits for every job (tests and shutdown)."""
        while self.pending:
            self._start(self.pending.pop(0))
        while self.tasks:
            await asyncio.gather(*list(self.tasks), return_exceptions=True)

    async def shutdown(self) -> None:
        self.pending.clear()
        for t in list(self.tasks):
            t.cancel()
        await asyncio.gather(*list(self.tasks), return_exceptions=True)
        await render_pdf.close()

    # One job ------------------------------------------------------------------------------------

    async def _run(self, job: Job) -> None:
        async with self.sem:
            self.active += 1
            self.peak = max(self.peak, self.active)
            try:
                await self._produce(job)
            except Exception as exc:  # noqa: BLE001 - every failure is recorded on the run
                message = exc.message if isinstance(exc, AppError) else "The report could not be produced."
                if not isinstance(exc, AppError):
                    log.error("report run failed", exc_info=exc, extra={"run_id": str(job.run_id)})
                with contextlib.suppress(Exception):
                    async with self._tx(job.user_id, job.run_id) as conn:
                        await conn.execute(
                            "UPDATE hr.report_runs SET status = 'failed', error_text = %s,"
                            " finished_at = clock_timestamp() WHERE id = %s AND status IN ('queued',"
                            " 'running')",
                            (message[:300], job.run_id),
                        )
            finally:
                self.active -= 1

    async def _produce(self, job: Job) -> None:
        # The request that queued the run commits it around the time the job starts: wait for it.
        for _ in range(50):
            async with self._tx(job.user_id, job.run_id) as conn:
                cur = await conn.execute(
                    "UPDATE hr.report_runs SET status = 'running' WHERE id = %s AND status = 'queued'",
                    (job.run_id,),
                )
                started = cur.rowcount == 1
                if started:
                    data, row = await self._data(conn, job)
                    logo = self._images(data)
            if started:
                break
            await asyncio.sleep(0.2)
        else:
            raise AppError(409, "not_queued", "The report run was not found in the queue.")
        if job.kind == "letter":
            assert job.template_code is not None  # noqa: S101
            content = await render_letter(job.template_code, data, row or {}, job.fmt, logo)
        else:
            content = await render(data, job.fmt, logo)
        key = self._write(job, content)
        async with self._tx(job.user_id, job.run_id) as conn:
            await conn.execute(
                "UPDATE hr.report_runs SET status = 'done', storage_key = %s, mime_type ="
                " %s, size_bytes = %s,"
                " finished_at = clock_timestamp(),"
                " expires_at = clock_timestamp() + make_interval(days =>"
                " hr.param('report_file_retention_days')::int)"
                " WHERE id = %s",
                (key, MIME[job.fmt], len(content), job.run_id),
            )
        if job.email_to:
            await mailer.send_file(
                self.settings,
                job.email_to,
                data.title,
                f"{data.title}\n{data.stamp.text()}",
                file_name(data.title, job.fmt),
                MIME[job.fmt],
                content,
            )

    def _images(self, data: ReportData) -> str:
        """Loads the logo, signature and seal images of the letterhead as data URLs into
        data.images (by storage key); returns the logo's data URL ('' when none)."""
        head = data.letterhead
        keys = {head.logo_key} | {b.storage_key for b in head.signatures.values()} | {
            s.storage_key for s in head.seals
        }
        if self.store_root is not None:
            for key in keys - {""}:
                url = render_html.logo_data(path_for(self.store_root, key))
                if url:
                    data.images[key] = url
        return data.images.get(head.logo_key, "")

    async def _data(self, conn: AsyncConnection[Any], job: Job) -> tuple[ReportData, dict[str, Any] | None]:
        head = await letterhead(conn)
        stamp = await stamp_for(conn, job.run_id)
        max_rows = int(await fetch_val(conn, "SELECT hr.param('report_max_rows_file')") or 200000)
        if job.kind == "report":
            cat = await catalogue_row(conn, job.report_code or "")
            names, rows = await report_rows(conn, cat, job.params, max_rows + 1)
            if len(rows) > max_rows:
                raise AppError(
                    422,
                    "too_many_rows",
                    f"The report has more than {max_rows} rows; narrow the parameters and run it again.",
                )
            return ReportData(
                job.title, head, stamp, columns_with_labels(names, cat["column_labels"]), rows, job.params
            ), None
        if job.kind in ("adhoc", "saved"):
            result = await adhoc_result(conn, job.dataset_code or "", job.definition)
            names = visible_columns(list(result.get("columns") or []))
            labels = await adhoc_labels(conn, job.dataset_code or "")
            return ReportData(
                job.title,
                head,
                stamp,
                [(n, labels.get(n) or label_of(n)) for n in names],
                list(result.get("rows") or []),
                job.params,
            ), None
        tpl = await letter_src.template(conn, job.template_code or "")
        row = await letter_src.record(conn, tpl, job.record_id, job.fiscal_year)
        return ReportData(str(tpl["name_en"]), head, stamp, [], [], {}), row

    def _write(self, job: Job, content: bytes) -> str:
        if self.store_root is None:
            raise AppError(503, "store_not_configured", "The file store is not set up on this server.")
        now = dt.datetime.now(dt.UTC)
        key = f"reports/{now:%Y}/{now:%m}/{job.run_id}.{job.fmt}"
        path = self.store_root / key
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(path.suffix + ".part")
        tmp.write_bytes(content)
        tmp.replace(path)
        return key


def file_name(title: str, fmt: str) -> str:
    base = re.sub(r"[^A-Za-z0-9]+", "_", title).strip("_")[:60] or "report"
    return f"{base}.{fmt}"


def report_path(root: Path | None, key: str | None) -> Path | None:
    """The stored report file of a run; None when the key is not a report key."""
    if (
        root is None
        or not key
        or not re.fullmatch(r"reports/\d{4}/\d{2}/[0-9a-f-]{36}\.(pdf|xlsx|docx|html|csv)", key)
    ):
        return None
    path = (root / key).resolve()
    return path if (root / "reports").resolve() in path.parents else None


# --- Ad-hoc ---------------------------------------------------------------------------------------


async def adhoc_result(conn: AsyncConnection[Any], dataset_code: str, definition: Any) -> dict[str, Any]:
    result = await fetch_val(conn, "SELECT hr.run_adhoc_report(%s, %s)", (Jsonb(definition), dataset_code))
    return dict(result or {})


async def adhoc_labels(conn: AsyncConnection[Any], dataset_code: str) -> dict[str, str]:
    rows = await fetch_all(
        conn,
        "SELECT c.column_name, c.label_en FROM hr.adhoc_dataset_columns c"
        " JOIN hr.adhoc_datasets d ON d.id = c.dataset_id WHERE d.dataset_code = %s",
        (dataset_code,),
    )
    return {r["column_name"]: r["label_en"] for r in rows}


async def queue(
    conn: AsyncConnection[Any],
    *,
    report_code: str | None = None,
    saved_id: Any = None,
    template_code: str | None = None,
    record_id: Any = None,
    params: Mapping[str, Any] | None = None,
    fmt: str,
) -> uuid.UUID:
    row = await fetch_one(
        conn,
        "SELECT run_id FROM hr.queue_report_run(%s, %s, %s, %s, %s, %s)",
        (report_code, saved_id, template_code, record_id, Jsonb(dict(params or {})), fmt),
    )
    assert row is not None  # noqa: S101
    return row["run_id"]

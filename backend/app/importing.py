"""CSV imports (spec 32 G): read and check the file, then try every row.

read_csv: UTF-8 with or without a byte-order mark, the header must be exactly the
expected columns (in any order), at most 5,000 rows; empty cells become None.

run_rows: every row is really inserted, each in its own savepoint inside one outer
savepoint, so a dry run checks exactly the database rules a commit would, and later rows
can use rows inserted earlier in the same file (a child after its parent).
  commit=False -> every row reported 'ok' or its error; then everything is rolled back.
  commit=True  -> all rows applied, or, if any row failed, nothing (422 'import_failed'
                  with every row's result).
"""

import csv
import io
from collections.abc import Awaitable, Callable, Sequence
from dataclasses import dataclass
from typing import Any

import psycopg
from fastapi import UploadFile
from psycopg import AsyncConnection

from app.errors import AppError, map_db_error

MAX_ROWS = 5000
MAX_BYTES = 10 * 1024 * 1024
OK = "ok"


@dataclass(slots=True)
class CsvRow:
    no: int  # line number in the file; the header is line 1
    data: dict[str, str | None]


async def read_csv(upload: UploadFile, expected: Sequence[str]) -> list[CsvRow]:
    raw = await upload.read(MAX_BYTES + 1)
    if len(raw) > MAX_BYTES:
        raise AppError(422, "file_too_large", f"The file is larger than {MAX_BYTES // (1024 * 1024)} MB.")
    return parse_csv(raw, expected)


async def read_table(upload: UploadFile, expected: Sequence[str]) -> list[CsvRow]:
    """read_csv, or the first sheet of an Excel workbook (.xlsx) with the same header row.
    Excel dates become YYYY-MM-DD; whole numbers lose a trailing '.0'."""
    raw = await upload.read(MAX_BYTES + 1)
    if len(raw) > MAX_BYTES:
        raise AppError(422, "file_too_large", f"The file is larger than {MAX_BYTES // (1024 * 1024)} MB.")
    if (upload.filename or "").lower().endswith(".xlsx") or raw[:2] == b"PK":
        return parse_csv(xlsx_to_csv(raw), expected)
    return parse_csv(raw, expected)


def xlsx_to_csv(raw: bytes) -> bytes:
    import datetime as dt  # noqa: PLC0415

    from openpyxl import load_workbook  # noqa: PLC0415

    try:
        book = load_workbook(io.BytesIO(raw), read_only=True, data_only=True)
    except Exception:  # noqa: BLE001 - any unreadable workbook is the same input error
        raise AppError(422, "bad_file", "The file is not a readable Excel (.xlsx) workbook.") from None
    sheet = book.worksheets[0]
    out = io.StringIO()
    writer = csv.writer(out)
    for count, cells in enumerate(sheet.iter_rows(values_only=True)):
        if count > MAX_ROWS + 1:
            raise AppError(422, "too_many_rows", f"The file has more than {MAX_ROWS} rows.")
        row: list[str] = []
        for v in cells:
            if v is None:
                row.append("")
            elif isinstance(v, dt.datetime):
                row.append(v.date().isoformat())
            elif isinstance(v, dt.date):
                row.append(v.isoformat())
            elif isinstance(v, float) and v.is_integer():
                row.append(str(int(v)))
            else:
                row.append(str(v))
        while row and row[-1] == "":
            row.pop()
        writer.writerow(row)
    book.close()
    return out.getvalue().encode("utf-8")


def parse_csv(raw: bytes, expected: Sequence[str]) -> list[CsvRow]:
    try:
        text = raw.decode("utf-8-sig")  # strips a byte-order mark if there is one
    except UnicodeDecodeError:
        raise AppError(422, "bad_encoding", "The file is not UTF-8 text.") from None

    reader = csv.DictReader(io.StringIO(text, newline=""))
    header = [h.strip() for h in (reader.fieldnames or [])]
    missing = [c for c in expected if c not in header]
    extra = [c for c in header if c not in expected]
    if missing or extra or len(header) != len(set(header)):
        raise AppError(
            422,
            "bad_header",
            "The header row does not match the expected columns.",
            {"expected": list(expected), "missing": missing, "extra": extra},
        )
    reader.fieldnames = header

    rows: list[CsvRow] = []
    for line_no, record in enumerate(reader, start=2):
        if len(rows) >= MAX_ROWS:
            raise AppError(422, "too_many_rows", f"The file has more than {MAX_ROWS} rows.")
        if None in record:  # more cells than header columns
            raise AppError(422, "bad_row", f"Row {line_no} has more cells than the header.", {"row": line_no})
        data = {k: (v.strip() or None) if isinstance(v, str) else None for k, v in record.items()}
        if all(v is None for v in data.values()):
            continue  # blank line
        rows.append(CsvRow(line_no, data))
    if not rows:
        raise AppError(422, "empty_file", "The file has no data rows.")
    return rows


def dependency_order(
    rows: Sequence[CsvRow], key: str, parent_key: str
) -> tuple[list[CsvRow], dict[int, str]]:
    """Rows ordered so that a parent in the file comes before its children. Returns
    (ordered rows, {row no: error}) - duplicate keys and parent cycles are errors and are
    left out of the order. Parents not in the file are looked up in the database later."""
    errors: dict[int, str] = {}
    by_key: dict[str, CsvRow] = {}
    for row in rows:
        code = row.data.get(key)
        if code is None:
            errors[row.no] = f"{key} is empty"
        elif code in by_key:
            errors[row.no] = f"{key} '{code}' appears twice in the file (row {by_key[code].no})"
        else:
            by_key[code] = row

    ordered: list[CsvRow] = []
    state: dict[str, str] = {}  # 'visiting' | 'done'

    def visit(code: str, path: list[str]) -> None:
        if state.get(code) == "done":
            return
        row = by_key[code]
        if state.get(code) == "visiting":
            for c in path[path.index(code) :]:
                errors[by_key[c].no] = f"parent_code cycle: {' -> '.join([*path[path.index(code) :], code])}"
            return
        state[code] = "visiting"
        parent = row.data.get(parent_key)
        if parent is not None and parent in by_key:
            visit(parent, [*path, code])
        state[code] = "done"
        if row.no not in errors:
            ordered.append(row)

    for code in by_key:
        visit(code, [])
    ordered = [r for r in ordered if r.no not in errors]
    return ordered, errors


class _Rollback(Exception):
    """Ends the outer savepoint with a rollback (dry run, or a commit with errors)."""


def _message(exc: Exception) -> str:
    if isinstance(exc, AppError):
        return exc.message
    if isinstance(exc, psycopg.Error):
        return map_db_error(exc)[2]
    raise exc


async def run_rows(
    conn: AsyncConnection[Any],
    rows: Sequence[CsvRow],
    apply_row: Callable[[AsyncConnection[Any], CsvRow], Awaitable[Any]],
    commit: bool,
    label: str,
    pre_errors: dict[int, str] | None = None,
    all_rows: Sequence[CsvRow] | None = None,
) -> dict[str, Any]:
    """Tries every row of `rows` in the given order (see the module docstring). label names
    the column shown with each result (e.g. office_code); pre_errors are rows already
    refused (e.g. by dependency_order), all_rows the whole file for the report."""
    results: dict[int, str] = dict(pre_errors or {})
    labels = {row.no: row.data.get(label) for row in (all_rows or rows)}
    try:
        async with conn.transaction():  # outer savepoint
            for row in rows:
                if row.no in results:
                    continue
                try:
                    async with conn.transaction():  # one savepoint per row
                        await apply_row(conn, row)
                    results[row.no] = OK
                except (AppError, psycopg.Error) as exc:
                    results[row.no] = _message(exc)
            if not commit or any(r != OK for r in results.values()):
                raise _Rollback
    except _Rollback:
        pass

    report = [{"row": no, label: labels.get(no), "result": results[no]} for no in sorted(results)]
    failed = sum(1 for r in results.values() if r != OK)
    summary = {"committed": commit and failed == 0, "rows": len(report), "failed": failed, "results": report}
    if commit and failed:
        raise AppError(422, "import_failed", f"{failed} row(s) failed; nothing was imported.", summary)
    return summary


def rows_to_args(rows: Sequence[CsvRow]) -> list[dict[str, Any]]:
    """Rows as plain JSON for an approval request's payload."""
    return [{"no": r.no, "data": r.data} for r in rows]


def rows_from_args(items: Sequence[dict[str, Any]]) -> list[CsvRow]:
    return [CsvRow(int(i["no"]), dict(i["data"])) for i in items]

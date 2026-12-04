"""Backup of the database and the file store (spec 42 C).

    python -m app.backup run [--kind daily|weekly|monthly|manual]
    python -m app.backup verify [--latest | --id N]

Layout inside RAKUB_BACKUP_DIR:
    <kind>/rakub_<yyyymmdd_HHMM>/rakub_<yyyymmdd_HHMM>.dump   pg_dump -Fc --no-owner
    <kind>/rakub_<yyyymmdd_HHMM>/manifest.json                sha256 of the dump, file list
    files/...                                                 incremental copy of the file store

The tool reads the database (pg_dump) and copies the file store. It never restores,
drops or overwrites the live database, never deletes anything from the file store, and
deletes only old backup folders inside RAKUB_BACKUP_DIR (retention.py). Runs are recorded
in hr.backup_runs through hr.backup_start / backup_finish / backup_verified, which only
rakub_owner may call: the tool connects with RAKUB_BACKUP_DB_DSN (rakub_owner, password
from pgpass.conf).
"""

import datetime as dt
from typing import Any, Literal, Protocol

import psycopg
from psycopg.rows import dict_row

Kind = Literal["daily", "weekly", "monthly", "manual"]
KINDS: tuple[Kind, ...] = ("daily", "weekly", "monthly", "manual")
SUNDAY = 6


def scheduled_kind(day: dt.date) -> Kind:
    """The kind of a scheduled run: 1st of the month -> monthly, Sunday -> weekly, else daily."""
    if day.day == 1:
        return "monthly"
    if day.weekday() == SUNDAY:
        return "weekly"
    return "daily"


class BackupLog(Protocol):
    """Where backup runs are recorded (hr.backup_runs; tests use an in-memory log)."""

    def start(self, kind: Kind) -> int: ...

    def finish(
        self,
        run_id: int,
        status: str,
        dump_file: str | None,
        dump_bytes: int | None,
        files_copied: int | None,
        manifest_sha256: str | None,
        error: str | None,
    ) -> None: ...

    def verified(self, run_id: int, status: str, error: str | None) -> None: ...

    def get(self, run_id: int) -> dict[str, Any] | None: ...

    def latest_ok(self) -> dict[str, Any] | None: ...


class PgBackupLog:
    """hr.backup_runs over a rakub_owner connection (one short connection per call, so a
    long pg_dump does not hold a connection open)."""

    def __init__(self, dsn: str) -> None:
        self._dsn = dsn

    def _connect(self) -> psycopg.Connection[Any]:
        return psycopg.connect(
            self._dsn, application_name="rakub-backup", connect_timeout=10, autocommit=True
        )

    def start(self, kind: Kind) -> int:
        with self._connect() as conn:
            row = conn.execute("SELECT hr.backup_start(%s)", (kind,)).fetchone()
        assert row is not None  # noqa: S101 - the function always returns the new id
        return int(row[0])

    def finish(
        self,
        run_id: int,
        status: str,
        dump_file: str | None,
        dump_bytes: int | None,
        files_copied: int | None,
        manifest_sha256: str | None,
        error: str | None,
    ) -> None:
        with self._connect() as conn:
            conn.execute(
                "SELECT hr.backup_finish(%s, %s, %s, %s, %s, %s, %s)",
                (run_id, status, dump_file, dump_bytes, files_copied, manifest_sha256, error),
            )

    def verified(self, run_id: int, status: str, error: str | None) -> None:
        with self._connect() as conn:
            conn.execute("SELECT hr.backup_verified(%s, %s, %s)", (run_id, status, error))

    def get(self, run_id: int) -> dict[str, Any] | None:
        with self._connect() as conn, conn.cursor(row_factory=dict_row) as cur:
            return cur.execute("SELECT * FROM hr.backup_runs WHERE id = %s", (run_id,)).fetchone()

    def latest_ok(self) -> dict[str, Any] | None:
        with self._connect() as conn, conn.cursor(row_factory=dict_row) as cur:
            return cur.execute(
                "SELECT * FROM hr.backup_runs WHERE status = 'ok' ORDER BY started_at DESC, id DESC LIMIT 1"
            ).fetchone()

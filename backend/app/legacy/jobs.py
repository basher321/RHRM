"""Legacy import from the web (Settings > Data Upload > Old HR system database).

The uploaded dump is kept in <file store>/legacy_import/<job id>/dump.sql. Each run
(check = dry run, then import = commit) works in its own thread over its own database
connection, because a full dump takes minutes; the screen asks for the state every few
seconds. One run at a time. The problem reports are written next to the dump and are
downloaded from the screen. After a successful import the dump file is removed.

Job states live in memory: after a server restart the screen starts again from upload.
"""

import logging
import threading
import uuid
from collections import Counter
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import psycopg

from app.config import Settings
from app.legacy import importer

log = logging.getLogger("rakub.legacy")

REPORT_FILES = ("legacy_import_problems.csv", "legacy_unmapped_fields.csv")
DUMP_NAME = "dump.sql"
MAX_DUMP_BYTES = 512 * 1024 * 1024
_MARK = "CREATE TABLE `personal`"


@dataclass
class Job:
    id: str
    user_id: str
    client_ip: str
    folder: Path
    file_name: str
    size: int
    state: str = "waiting"  # waiting, checking, checked, importing, imported, failed
    error: str | None = None
    committed: bool = False
    loaded: dict[str, int] = field(default_factory=dict)
    problems: int = 0
    summary: list[dict[str, Any]] = field(default_factory=list)

    def out(self) -> dict[str, Any]:
        return {
            "job_id": self.id,
            "file_name": self.file_name,
            "size": self.size,
            "state": self.state,
            "error": self.error,
            "committed": self.committed,
            "loaded": self.loaded,
            "problems": self.problems,
            "summary": self.summary,
            "reports": [n for n in REPORT_FILES if (self.folder / n).is_file()],
        }


class Busy(Exception):
    """Another check or import is running."""


class LegacyJobs:
    def __init__(self, settings: Settings, store_root: Path) -> None:
        self.settings = settings
        self.root = store_root / "legacy_import"
        self.jobs: dict[str, Job] = {}
        self.lock = threading.Lock()
        self.threads: list[threading.Thread] = []

    def new_job(self, user_id: str, client_ip: str, file_name: str) -> Job:
        jid = str(uuid.uuid4())
        folder = self.root / jid
        folder.mkdir(parents=True, exist_ok=False)
        job = Job(jid, user_id, client_ip, folder, file_name, 0)
        self.jobs[jid] = job
        return job

    def running(self) -> bool:
        return any(j.state in ("checking", "importing") for j in self.jobs.values())

    def start(self, job: Job, commit: bool) -> None:
        with self.lock:
            if self.running():
                raise Busy
            job.state = "importing" if commit else "checking"
            job.error = None
        t = threading.Thread(target=self._run, args=(job, commit), name=f"legacy-{job.id}", daemon=True)
        self.threads.append(t)
        t.start()

    def _run(self, job: Job, commit: bool) -> None:
        dump = job.folder / DUMP_NAME
        try:
            if not _looks_like_dump(dump):
                raise importer.Skip(
                    "This file is not the old HR system's database dump (no 'personal' table)."
                )
            key = self.settings.enc_key.get_secret_value() if self.settings.enc_key else None
            with psycopg.connect(
                self.settings.db_dsn.get_secret_value(),
                application_name="rakub-legacy-import",
                connect_timeout=10,
            ) as conn:
                report = importer.run(conn, dump, job.folder, commit, key, job.user_id, job.client_ip)
            job.loaded = dict(sorted(report.loaded.items()))
            job.problems = len(report.problems)
            counts = Counter((p[0], p[3]) for p in report.problems)
            job.summary = [{"table": t, "field": f, "count": n} for (t, f), n in counts.most_common(40)]
            job.committed = commit
            job.state = "imported" if commit else "checked"
            if commit:
                dump.unlink(missing_ok=True)
        except KeyError as exc:
            job.state = "failed"
            job.error = f"The file lacks the old system's column {exc}; it is not the full dump."
        except importer.Skip as exc:
            job.state, job.error = "failed", str(exc)
        except psycopg.Error as exc:
            message = (exc.diag.message_primary if exc.diag else None) or type(exc).__name__
            job.state, job.error = "failed", f"Database error: {message}"
        except Exception as exc:
            log.exception("legacy import %s failed", job.id)
            job.state, job.error = "failed", f"Unexpected error: {type(exc).__name__}"

    def wait(self) -> None:
        """Tests: wait for every started run to end."""
        for t in self.threads:
            t.join()


def _looks_like_dump(path: Path) -> bool:
    if not path.is_file():
        return False
    with open(path, encoding="utf-8", errors="replace") as f:
        return any(line.startswith(_MARK) for line in f)

"""A backup run: pg_dump, file store copy, manifest, record, retention (spec 42 C)."""

import datetime as dt
import json
import logging
import os
import re
import shutil
import subprocess  # noqa: S404 - runs the PostgreSQL client tools with a fixed argument list
import sys
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path

from app.backup import BackupLog, Kind
from app.backup.files import copy_changed, sha256_of
from app.backup.retention import apply_retention, keep_counts
from app.config import OpsSettings
from app.logging_setup import DHAKA

log = logging.getLogger("rakub.backup")

DumpFunc = Callable[[Path], None]
MANIFEST = "manifest.json"
FILES_DIR = "files"
FOLDER_NAME = re.compile(r"^rakub_\d{8}_\d{4}(_\d+)?$")
DUMP_TIMEOUT_SECONDS = 6 * 3600


class BackupError(RuntimeError):
    pass


def pg_tool(ops: OpsSettings, name: str) -> str:
    """Full path of pg_dump / pg_restore: RAKUB_PG_BIN, then PATH, then the newest
    PostgreSQL under Program Files."""
    exe = name + (".exe" if sys.platform == "win32" else "")
    if ops.pg_bin is not None:
        path = ops.pg_bin / exe
        if path.is_file():
            return str(path)
        raise BackupError(f"{exe} not found in RAKUB_PG_BIN")
    found = shutil.which(name)
    if found:
        return found
    program_files = os.environ.get("ProgramFiles")
    if program_files:
        candidates = sorted(
            Path(program_files, "PostgreSQL").glob(f"*/bin/{exe}"),
            key=lambda p: int(re.sub(r"\D", "", p.parent.parent.name) or 0),
        )
        if candidates:
            return str(candidates[-1])
    raise BackupError(f"{exe} not found; set RAKUB_PG_BIN")


def pg_dump(ops: OpsSettings) -> DumpFunc:
    """The real dump: pg_dump -Fc --no-owner of the database named in RAKUB_BACKUP_DB_DSN.
    The password comes from pgpass.conf; the DSN is never printed."""
    if ops.backup_db_dsn is None:
        raise BackupError("RAKUB_BACKUP_DB_DSN is not set")
    exe = pg_tool(ops, "pg_dump")
    dsn = ops.backup_db_dsn.get_secret_value()

    def run(out: Path) -> None:
        done = subprocess.run(  # noqa: S603 - fixed program and arguments, no shell
            [exe, "--format=custom", "--no-owner", "--no-password", f"--file={out}", f"--dbname={dsn}"],
            capture_output=True,
            text=True,
            timeout=DUMP_TIMEOUT_SECONDS,
            check=False,
        )
        if done.returncode != 0:
            detail = (done.stderr or "").strip().splitlines()
            raise BackupError("pg_dump failed: " + (detail[-1] if detail else f"exit {done.returncode}"))

    return run


@dataclass(frozen=True, slots=True)
class RunResult:
    run_id: int
    status: str
    folder: Path | None
    dump_file: Path | None
    files_copied: int
    removed: list[Path]
    error: str | None = None


def _new_folder(kind_dir: Path, now: dt.datetime) -> Path:
    base = f"rakub_{now:%Y%m%d_%H%M}"
    folder = kind_dir / base
    n = 2
    while folder.exists():
        folder = kind_dir / f"{base}_{n}"
        n += 1
    folder.mkdir(parents=True)
    return folder


def run_backup(
    ops: OpsSettings,
    backup_log: BackupLog,
    kind: Kind,
    dump: DumpFunc | None = None,
    now: dt.datetime | None = None,
) -> RunResult:
    if ops.backup_dir is None:
        raise BackupError("RAKUB_BACKUP_DIR is not set")
    root = ops.backup_dir.resolve()
    dump_func = dump or pg_dump(ops)
    stamp = (now or dt.datetime.now(DHAKA)).astimezone(DHAKA)
    run_id = backup_log.start(kind)
    folder: Path | None = None
    part: Path | None = None
    try:
        folder = _new_folder(root / kind, stamp)
        dump_file = folder / f"{folder.name}.dump"
        part = dump_file.with_name(dump_file.name + ".part")
        dump_func(part)
        part.replace(dump_file)
        part = None
        dump_sha = sha256_of(dump_file)
        dump_bytes = dump_file.stat().st_size

        copied_files: list[dict[str, object]] = []
        files_copied = 0
        if ops.file_store_dir is not None and ops.file_store_dir.is_dir():
            copied = copy_changed(ops.file_store_dir, root / FILES_DIR)
            files_copied, copied_files = copied.copied, copied.files

        manifest = {
            "backup_id": run_id,
            "kind": kind,
            "created_at": stamp.isoformat(timespec="seconds"),
            "dump_file": dump_file.name,
            "dump_bytes": dump_bytes,
            "dump_sha256": dump_sha,
            "files_dir": FILES_DIR,
            "files_copied": files_copied,
            "files": copied_files,
        }
        manifest_path = folder / MANIFEST
        manifest_path.write_text(json.dumps(manifest, indent=1), encoding="utf-8")
        manifest_sha = sha256_of(manifest_path)
        backup_log.finish(run_id, "ok", str(dump_file), dump_bytes, files_copied, manifest_sha, None)
    except Exception as exc:
        if part is not None and part.exists():
            part.unlink()
        error = f"{type(exc).__name__}: {str(exc).splitlines()[0] if str(exc) else ''}"[:300]
        backup_log.finish(run_id, "failed", None, None, None, None, error)
        log.error("backup failed", extra={"error_code": "backup_failed"})
        return RunResult(run_id, "failed", folder, None, 0, [], error)

    removed = apply_retention(root, keep_counts(ops))
    log.info("backup ok")
    return RunResult(run_id, "ok", folder, dump_file, files_copied, removed)

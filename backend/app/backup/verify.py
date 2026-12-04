"""Verification of a backup (spec 42 C): the manifest matches what was recorded, the dump
matches the manifest's sha256, every listed file is in the file store copy, and
pg_restore --list reads the dump and lists hr.employees and hr.pf_ledger. Nothing is
restored anywhere."""

import json
import re
import subprocess  # noqa: S404 - runs pg_restore --list with a fixed argument list
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path

from app.backup import BackupLog
from app.backup.dump import FILES_DIR, MANIFEST, BackupError, pg_tool
from app.backup.files import sha256_of
from app.config import OpsSettings

ListFunc = Callable[[Path], str]
REQUIRED_TABLES = ("employees", "pf_ledger")
LIST_TIMEOUT_SECONDS = 600


def pg_restore_list(ops: OpsSettings) -> ListFunc:
    exe = pg_tool(ops, "pg_restore")

    def run(dump: Path) -> str:
        done = subprocess.run(  # noqa: S603 - fixed program and arguments, no shell
            [exe, "--list", str(dump)],
            capture_output=True,
            text=True,
            timeout=LIST_TIMEOUT_SECONDS,
            check=False,
        )
        if done.returncode != 0:
            detail = (done.stderr or "").strip().splitlines()
            raise BackupError(
                "pg_restore --list failed: " + (detail[-1] if detail else f"exit {done.returncode}")
            )
        return done.stdout

    return run


@dataclass(frozen=True, slots=True)
class VerifyResult:
    run_id: int
    status: str
    problems: list[str]


def check_backup(
    dump_file: Path, manifest_sha256: str | None, list_func: ListFunc, files_root: Path | None
) -> list[str]:
    problems: list[str] = []
    manifest_path = dump_file.parent / MANIFEST
    if not manifest_path.is_file():
        return ["manifest.json is missing"]
    if manifest_sha256 and sha256_of(manifest_path) != manifest_sha256:
        problems.append("manifest.json differs from the recorded checksum")
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    if not dump_file.is_file():
        return [*problems, "the dump file is missing"]
    if sha256_of(dump_file) != manifest.get("dump_sha256"):
        problems.append("the dump file differs from the manifest checksum")
    if files_root is not None:
        missing = [f["path"] for f in manifest.get("files", []) if not (files_root / f["path"]).is_file()]
        if missing:
            problems.append(f"{len(missing)} file(s) missing from the file store copy")
    if not problems:
        try:
            listing = list_func(dump_file)
        except BackupError as exc:
            problems.append(str(exc))
        else:
            for table in REQUIRED_TABLES:
                if not re.search(rf"\bTABLE (DATA )?hr {table}\b", listing):
                    problems.append(f"hr.{table} is not in the dump")
    return problems


def verify_backup(
    ops: OpsSettings,
    backup_log: BackupLog,
    run_id: int | None = None,
    list_func: ListFunc | None = None,
) -> VerifyResult:
    """Verifies run `run_id`, or the latest successful run, and records the result."""
    row = backup_log.get(run_id) if run_id is not None else backup_log.latest_ok()
    if row is None:
        raise BackupError("no such backup run" if run_id is not None else "no successful backup to verify")
    if row["status"] != "ok" or not row.get("dump_file"):
        problems = ["the backup run did not finish ok"]
    else:
        files_root = ops.backup_dir.resolve() / FILES_DIR if ops.backup_dir is not None else None
        problems = check_backup(
            Path(row["dump_file"]), row.get("manifest_sha256"), list_func or pg_restore_list(ops), files_root
        )
    status = "failed" if problems else "ok"
    backup_log.verified(int(row["id"]), status, "; ".join(problems)[:300] if problems else None)
    return VerifyResult(int(row["id"]), status, problems)

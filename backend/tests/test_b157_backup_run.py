"""b157: with a temporary backup dir and a fake pg_dump, a run writes the dump, copies
changed files only, writes a manifest and records ok.

This module also holds the backup helpers used by b158 and b159 (MemoryLog, ops_for,
fake_dump)."""

import datetime as dt
import json
import os
from pathlib import Path
from typing import Any

from app.backup.dump import run_backup
from app.backup.files import sha256_of
from app.config import OpsSettings
from app.logging_setup import DHAKA


class MemoryLog:
    """hr.backup_runs in memory (the real functions are owner-only)."""

    def __init__(self) -> None:
        self.rows: dict[int, dict[str, Any]] = {}

    def start(self, kind: str) -> int:
        run_id = len(self.rows) + 1
        self.rows[run_id] = {"id": run_id, "kind": kind, "status": "running", "verify_status": None}
        return run_id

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
        self.rows[run_id].update(
            status=status,
            dump_file=dump_file,
            dump_bytes=dump_bytes,
            files_copied=files_copied,
            manifest_sha256=manifest_sha256,
            error_text=error,
        )

    def verified(self, run_id: int, status: str, error: str | None) -> None:
        self.rows[run_id].update(verify_status=status, verify_error=error)

    def get(self, run_id: int) -> dict[str, Any] | None:
        return self.rows.get(run_id)

    def latest_ok(self) -> dict[str, Any] | None:
        done = [r for r in self.rows.values() if r["status"] == "ok"]
        return done[-1] if done else None


def ops_for(tmp_path: Path) -> OpsSettings:
    store = tmp_path / "store"
    store.mkdir(exist_ok=True)
    return OpsSettings(_env_file=None, backup_dir=tmp_path / "backups", file_store_dir=store)  # type: ignore[call-arg]


FAKE_TOC = (
    ";\n; Archive created\n;\n"
    "1; 1259 1 TABLE hr employees rakub_owner\n"
    "2; 1259 2 TABLE hr pf_ledger rakub_owner\n"
)


def fake_dump(out: Path) -> None:
    out.write_text(FAKE_TOC, encoding="utf-8")


def fake_list(dump: Path) -> str:
    return dump.read_text(encoding="utf-8")


def at(minute: int) -> dt.datetime:
    return dt.datetime(2026, 11, 24, 10, minute, tzinfo=DHAKA)


def test_backup_run(tmp_path: Path) -> None:
    ops = ops_for(tmp_path)
    assert ops.file_store_dir is not None
    (ops.file_store_dir / "ab").mkdir()
    (ops.file_store_dir / "ab" / "one.bin").write_bytes(b"one")
    (ops.file_store_dir / "two.bin").write_bytes(b"two")
    (ops.file_store_dir / "upload.part").write_bytes(b"unfinished")
    log = MemoryLog()

    first = run_backup(ops, log, "manual", dump=fake_dump, now=at(0))
    assert first.status == "ok", first.error
    assert first.files_copied == 2
    assert first.dump_file is not None and first.dump_file.is_file()
    assert first.dump_file.parent.parent.name == "manual"
    assert first.dump_file.name == "rakub_20261124_1000.dump"

    row = log.rows[first.run_id]
    assert row["status"] == "ok" and row["dump_file"] == str(first.dump_file)
    assert row["dump_bytes"] == first.dump_file.stat().st_size and row["files_copied"] == 2
    manifest_path = first.dump_file.parent / "manifest.json"
    assert row["manifest_sha256"] == sha256_of(manifest_path)
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    assert manifest["dump_sha256"] == sha256_of(first.dump_file)
    assert [f["path"] for f in manifest["files"]] == ["ab/one.bin", "two.bin"]
    assert ops.backup_dir is not None
    assert (ops.backup_dir / "files" / "ab" / "one.bin").read_bytes() == b"one"
    assert not (ops.backup_dir / "files" / "upload.part").exists()

    # Second run: only the changed file is copied; nothing in the source is removed.
    changed = ops.file_store_dir / "two.bin"
    changed.write_bytes(b"two, changed")
    os.utime(changed, ns=(changed.stat().st_atime_ns, changed.stat().st_mtime_ns + 5_000_000_000))
    second = run_backup(ops, log, "manual", dump=fake_dump, now=at(0))
    assert second.status == "ok" and second.files_copied == 1
    assert second.dump_file is not None and second.dump_file.parent.name == "rakub_20261124_1000_2"
    assert (ops.backup_dir / "files" / "two.bin").read_bytes() == b"two, changed"
    assert (ops.file_store_dir / "upload.part").exists()


def test_backup_failure_recorded(tmp_path: Path) -> None:
    ops = ops_for(tmp_path)
    log = MemoryLog()

    def broken(out: Path) -> None:
        out.write_bytes(b"partial")
        raise RuntimeError("pg_dump failed: connection refused")

    result = run_backup(ops, log, "daily", dump=broken, now=at(1))
    assert result.status == "failed"
    assert log.rows[result.run_id]["status"] == "failed"
    assert "connection refused" in log.rows[result.run_id]["error_text"]
    assert result.folder is not None and not list(result.folder.glob("*.part"))

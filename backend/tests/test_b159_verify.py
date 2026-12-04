"""b159: a tampered dump fails verification with verify_status 'failed'; an untouched one
passes."""

from pathlib import Path

from app.backup.dump import run_backup
from app.backup.verify import verify_backup
from tests.test_b157_backup_run import MemoryLog, at, fake_dump, fake_list, ops_for


def test_verify(tmp_path: Path) -> None:
    ops = ops_for(tmp_path)
    log = MemoryLog()
    good = run_backup(ops, log, "daily", dump=fake_dump, now=at(0))
    assert good.status == "ok"

    checked = verify_backup(ops, log, list_func=fake_list)
    assert checked.status == "ok" and checked.problems == []
    assert log.rows[good.run_id]["verify_status"] == "ok"

    assert good.dump_file is not None
    with good.dump_file.open("ab") as handle:
        handle.write(b"tampered")
    checked = verify_backup(ops, log, good.run_id, list_func=fake_list)
    assert checked.status == "failed"
    assert any("differs from the manifest" in p for p in checked.problems)
    assert log.rows[good.run_id]["verify_status"] == "failed"


def test_verify_missing_table(tmp_path: Path) -> None:
    ops = ops_for(tmp_path)
    log = MemoryLog()

    def thin_dump(out: Path) -> None:
        out.write_text("1; 1259 1 TABLE hr employees rakub_owner\n", encoding="utf-8")

    run_backup(ops, log, "daily", dump=thin_dump, now=at(0))
    checked = verify_backup(ops, log, list_func=fake_list)
    assert checked.status == "failed" and checked.problems == ["hr.pf_ledger is not in the dump"]

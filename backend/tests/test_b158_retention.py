"""b158: with 20 fake daily folders, retention keeps 14 and never deletes outside the
backup dir or the latest successful backup."""

from pathlib import Path

from app.backup.retention import apply_retention


def _folder(root: Path, kind: str, day: int, manifest: bool = True) -> Path:
    folder = root / kind / f"rakub_202611{day:02d}_2330"
    folder.mkdir(parents=True)
    (folder / f"{folder.name}.dump").write_bytes(b"dump")
    if manifest:
        (folder / "manifest.json").write_text("{}", encoding="utf-8")
    return folder


KEEP = {"daily": 14, "weekly": 8, "monthly": 12, "manual": 10}


def test_retention(tmp_path: Path) -> None:
    root = tmp_path / "backups"
    folders = [_folder(root, "daily", day) for day in range(1, 21)]
    outside = tmp_path / "daily_elsewhere"
    outside.mkdir()
    (outside / "rakub_20260101_2330.dump").write_bytes(b"not ours")
    (root / "files").mkdir()
    (root / "files" / "doc.bin").write_bytes(b"file store copy")
    odd = root / "daily" / "notes"
    odd.mkdir()

    removed = apply_retention(root, KEEP)
    assert sorted(removed) == sorted(folders[:6])
    left = sorted(p.name for p in (root / "daily").iterdir())
    assert len([n for n in left if n.startswith("rakub_")]) == 14 and "notes" in left
    assert (outside / "rakub_20260101_2330.dump").exists()
    assert (root / "files" / "doc.bin").exists()


def test_latest_successful_is_kept(tmp_path: Path) -> None:
    """Only the oldest backup finished (the newer ones have no manifest): it stays."""
    root = tmp_path / "backups"
    oldest = _folder(root, "daily", 1, manifest=True)
    for day in range(2, 21):
        _folder(root, "daily", day, manifest=False)
    removed = apply_retention(root, KEEP)
    assert oldest.exists() and oldest not in removed
    assert len(removed) == 5


def test_folder_with_other_files_is_left(tmp_path: Path) -> None:
    root = tmp_path / "backups"
    for day in range(1, 17):
        _folder(root, "daily", day)
    extra = root / "daily" / "rakub_20261101_2330" / "someone_elses.txt"
    extra.write_text("keep me", encoding="utf-8")
    removed = apply_retention(root, KEEP)
    assert extra.exists()
    assert [p.name for p in removed] == ["rakub_20261102_2330"]

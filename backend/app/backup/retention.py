"""Retention of backup folders (spec 42 C).

For each kind, the newest N folders are kept (daily 14, weekly 8, monthly 12, manual 10
by default). Only folders named rakub_<yyyymmdd_HHMM>[_n] directly inside
<backup_dir>/<kind> are ever touched; inside them only the dump, its unfinished '.part'
and manifest.json are deleted, then the empty folder is removed (a folder holding
anything else is left whole). The most recent successful backup (newest folder with a
manifest, over every kind) is never deleted. The file store copy (<backup_dir>/files) is
never deleted.
"""

import logging
import re
from pathlib import Path

from app.config import OpsSettings

log = logging.getLogger("rakub.backup")

FOLDER = re.compile(r"^rakub_(\d{8}_\d{4})(?:_(\d+))?$")
KIND_DIRS = ("daily", "weekly", "monthly", "manual")
OWN_FILES = re.compile(r"^rakub_\d{8}_\d{4}(_\d+)?\.dump(\.part)?$|^manifest\.json$")


def keep_counts(ops: OpsSettings) -> dict[str, int]:
    return {
        "daily": ops.backup_keep_daily,
        "weekly": ops.backup_keep_weekly,
        "monthly": ops.backup_keep_monthly,
        "manual": ops.backup_keep_manual,
    }


def _sort_key(folder: Path) -> tuple[str, int]:
    match = FOLDER.match(folder.name)
    assert match is not None  # noqa: S101 - only matching folders are listed
    return match.group(1), int(match.group(2) or 1)


def backup_folders(kind_dir: Path) -> list[Path]:
    """Backup folders of one kind, newest first."""
    if not kind_dir.is_dir():
        return []
    found = [p for p in kind_dir.iterdir() if p.is_dir() and not p.is_symlink() and FOLDER.match(p.name)]
    return sorted(found, key=_sort_key, reverse=True)


def latest_successful(root: Path) -> Path | None:
    done = [f for kind in KIND_DIRS for f in backup_folders(root / kind) if (f / "manifest.json").is_file()]
    return max(done, key=_sort_key) if done else None


def _remove_folder(root: Path, kind_dir: Path, folder: Path) -> bool:
    resolved = folder.resolve()
    if resolved.parent != kind_dir.resolve() or not resolved.is_relative_to(root):
        log.warning("retention: folder outside the backup directory left alone")
        return False
    items = list(resolved.iterdir())
    if any(not item.is_file() or item.is_symlink() or not OWN_FILES.match(item.name) for item in items):
        log.warning("retention: folder holds other files and was left in place")
        return False
    for item in items:
        item.unlink()
    try:
        resolved.rmdir()
    except OSError:
        log.warning("retention: folder holds other files and was left in place")
        return False
    return True


def apply_retention(root: Path, keep: dict[str, int]) -> list[Path]:
    """Deletes old backup folders; returns the folders removed."""
    root = root.resolve()
    protect = latest_successful(root)
    removed: list[Path] = []
    for kind, count in keep.items():
        if kind not in KIND_DIRS:
            continue
        kind_dir = root / kind
        for folder in backup_folders(kind_dir)[max(count, 1) :]:
            if protect is not None and folder.resolve() == protect.resolve():
                continue
            if _remove_folder(root, kind_dir, folder):
                removed.append(folder)
    return removed

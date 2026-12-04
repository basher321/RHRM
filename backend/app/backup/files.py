"""Incremental copy of the file store into <backup_dir>/files (spec 42 C).

A file is copied when the copy is missing or differs in size or modification time
(shutil.copy2 keeps the time, so an unchanged file is never copied twice). Nothing is
ever deleted, in the source or in the copy. Unfinished uploads ('*.part') are skipped.
"""

import hashlib
import os
import shutil
from dataclasses import dataclass, field
from pathlib import Path

CHUNK = 1024 * 1024


def sha256_of(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        while chunk := handle.read(CHUNK):
            digest.update(chunk)
    return digest.hexdigest()


@dataclass
class CopyResult:
    copied: int = 0
    files: list[dict[str, object]] = field(default_factory=list)


def _same(src: os.stat_result, dest: Path) -> bool:
    try:
        st = dest.stat()
    except FileNotFoundError:
        return False
    return st.st_size == src.st_size and st.st_mtime_ns == src.st_mtime_ns


def copy_changed(source: Path, target: Path) -> CopyResult:
    """Copies new and changed files of `source` into `target`; returns how many were copied
    and the list of every source file (relative path with '/', size)."""
    result = CopyResult()
    source = source.resolve()
    for folder, _dirs, names in os.walk(source):
        for name in sorted(names):
            if name.endswith(".part"):
                continue
            src = Path(folder) / name
            rel = src.relative_to(source)
            st = src.stat()
            dest = target / rel
            if not _same(st, dest):
                dest.parent.mkdir(parents=True, exist_ok=True)
                tmp = dest.with_name(dest.name + ".copying")
                shutil.copy2(src, tmp)
                tmp.replace(dest)
                result.copied += 1
            result.files.append({"path": rel.as_posix(), "size": st.st_size})
    result.files.sort(key=lambda f: str(f["path"]))
    return result

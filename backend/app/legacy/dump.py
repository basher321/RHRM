"""Reader for the old HR system's MySQL/MariaDB dump (MySQL-Front format).

Only CREATE TABLE column names and INSERT INTO ... VALUES (...),(...); lines are read.
Nothing in the dump is executed. Values come back as Python str (or None for NULL);
MySQL backslash escapes are undone. Zero dates ('0000-00-00') and empty strings become
None so the importer never mistakes them for real values.
"""

import re
from collections.abc import Iterable, Iterator
from pathlib import Path

_CREATE = re.compile(r"CREATE TABLE `([^`]+)`")
_COLUMN = re.compile(r"  `([^`]+)` ")
_INSERT = re.compile(r"INSERT INTO `([^`]+)` VALUES ")
_ESC = {"0": "\0", "n": "\n", "r": "\r", "t": "\t", "Z": "\x1a", "b": "\b"}

Row = dict[str, str | None]


def _clean(v: str | None) -> str | None:
    if v is None:
        return None
    v = v.strip()
    if v == "" or v.startswith("0000-00-00"):
        return None
    return v


def _tuples(body: str) -> Iterator[list[str | None]]:
    """Yield the value lists of '(a,'b',NULL),(...);' one tuple at a time."""
    i, n = 0, len(body)
    rec: list[str | None] = []
    while i < n:
        c = body[i]
        if c == "(":
            rec = []
            i += 1
        elif c == ")":
            yield rec
            i += 1
        elif c in ",; \n\r":
            i += 1
        elif c == "'":
            i += 1
            out: list[str] = []
            while i < n:
                ch = body[i]
                if ch == "\\" and i + 1 < n:
                    nxt = body[i + 1]
                    out.append(_ESC.get(nxt, nxt))
                    i += 2
                elif ch == "'":
                    if i + 1 < n and body[i + 1] == "'":
                        out.append("'")
                        i += 2
                    else:
                        i += 1
                        break
                else:
                    out.append(ch)
                    i += 1
            rec.append("".join(out))
        else:
            j = i
            while j < n and body[j] not in ",)":
                j += 1
            token = body[i:j].strip()
            rec.append(None if token.upper() == "NULL" else token)
            i = j


def read_tables(path: str | Path, wanted: Iterable[str]) -> dict[str, list[Row]]:
    """Rows of the wanted tables as dicts keyed by column name (values cleaned)."""
    want = set(wanted)
    columns: dict[str, list[str]] = {}
    rows: dict[str, list[Row]] = {t: [] for t in want}
    current: str | None = None
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            m = _CREATE.match(line)
            if m:
                current = m.group(1)
                columns[current] = []
                continue
            if current is not None and line.startswith("  `"):
                cm = _COLUMN.match(line)
                if cm:
                    columns[current].append(cm.group(1))
                continue
            m = _INSERT.match(line)
            if m and m.group(1) in want:
                table = m.group(1)
                cols = columns[table]
                for rec in _tuples(line[m.end() :]):
                    rows[table].append({c: _clean(v) for c, v in zip(cols, rec, strict=False)})
    return rows

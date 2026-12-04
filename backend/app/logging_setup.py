"""JSON logging: one line per record, with secrets masked before anything is written.

Masking (SecretMaskingFilter, applied again by JsonFormatter as a second guard):
  * any field whose name looks secret (password, token, key, hash, dsn, secret,
    authorization, cookie) is replaced by '***';
  * in text: passwords in connection URLs, password=/token=/key=... pairs, Bearer
    tokens and argon2 hashes become '***';
  * runs of more than 8 digits (NID, E-TIN, account numbers) keep only the last 4.
request_id and user_id are left as they are so log lines can be correlated.
"""

import json
import logging
import logging.handlers
import re
import sys
import traceback
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any

# Asia/Dhaka is UTC+6 all year (no daylight saving); a fixed offset needs no tz database.
DHAKA = timezone(timedelta(hours=6), "Asia/Dhaka")

REQUEST_FIELDS = (
    "request_id",
    "user_id",
    "method",
    "path",
    "status",
    "duration_ms",
    "client_ip",
    "error_code",
    "exception_type",
)
_UNMASKED_FIELDS = frozenset({"request_id", "user_id", "time", "level", "logger"})

_SECRET_NAME = re.compile(
    r"pass(word)?|passwd|pwd|secret|token|api[_-]?key|enc[_-]?key|(^|_)key$|hash|dsn|authori[sz]ation|cookie",
    re.IGNORECASE,
)
_URL_PASSWORD = re.compile(r"(?i)\b([a-z][a-z0-9+.-]*://[^:/@\s]+:)([^@\s]+)(@)")
_PAIR = re.compile(
    r"(?i)\b(password|passwd|pwd|secret|token|api[_-]?key|enc[_-]?key|key|hash|authorization)"
    r"(\s*[=:]\s*)(\"[^\"]*\"|'[^']*'|[^\s,;&]+)"
)
_BEARER = re.compile(r"(?i)\bbearer\s+[A-Za-z0-9._~+/=-]+")
_ARGON2 = re.compile(r"\$argon2[a-z]*\$[^\s\"']+")
_LONG_DIGITS = re.compile(r"\d{9,}")

_STANDARD_ATTRS = frozenset(
    logging.LogRecord("", 0, "", 0, "", None, None).__dict__.keys() | {"message", "asctime", "taskName"}
)


def mask_text(text: str) -> str:
    text = _URL_PASSWORD.sub(r"\1***\3", text)
    text = _PAIR.sub(r"\1\2***", text)
    text = _BEARER.sub("Bearer ***", text)
    text = _ARGON2.sub("***", text)
    return _LONG_DIGITS.sub(lambda m: "*" * (len(m.group()) - 4) + m.group()[-4:], text)


def mask_value(name: str, value: Any) -> Any:
    if name in _UNMASKED_FIELDS:
        return value
    if _SECRET_NAME.search(name):
        return "***"
    if isinstance(value, str):
        return mask_text(value)
    if isinstance(value, dict):
        return {k: mask_value(str(k), v) for k, v in value.items()}
    if isinstance(value, list | tuple):
        return [mask_value(name, v) for v in value]
    return value


class SecretMaskingFilter(logging.Filter):
    """Masks the message and every extra field of a record before it is formatted."""

    def filter(self, record: logging.LogRecord) -> bool:
        record.msg = mask_text(record.getMessage())
        record.args = None
        for name, value in list(record.__dict__.items()):
            if name not in _STANDARD_ATTRS:
                setattr(record, name, mask_value(name, value))
        return True


class JsonFormatter(logging.Formatter):
    def format(self, record: logging.LogRecord) -> str:
        entry: dict[str, Any] = {
            "time": datetime.fromtimestamp(record.created, tz=DHAKA).isoformat(timespec="milliseconds"),
            "level": record.levelname,
            "logger": record.name,
            "message": record.getMessage(),
        }
        for field in REQUEST_FIELDS:
            value = getattr(record, field, None)
            if value is not None:
                entry[field] = value
        if record.exc_info and record.exc_info[1] is not None:
            entry["exception"] = "".join(traceback.format_exception(*record.exc_info))
        masked = {name: mask_value(name, value) for name, value in entry.items()}
        return json.dumps(masked, ensure_ascii=False, default=str)


LOG_FILE_NAME = "rakub.log"


def file_handler(log_dir: Path, keep_days: int = 30) -> logging.handlers.TimedRotatingFileHandler:
    """JSON lines in <log_dir>/rakub.log, rotated at midnight (rakub.log.YYYY-MM-DD) and kept
    for keep_days files (spec 42). Masking applies exactly as on stdout."""
    log_dir.mkdir(parents=True, exist_ok=True)
    handler = logging.handlers.TimedRotatingFileHandler(
        log_dir / LOG_FILE_NAME, when="midnight", backupCount=keep_days, encoding="utf-8", delay=True
    )
    handler.setFormatter(JsonFormatter())
    handler.addFilter(SecretMaskingFilter())
    return handler


def setup_logging(level: str, log_dir: Path | None = None, keep_days: int = 30) -> None:
    """JSON lines on stdout for the app and uvicorn (and in rotating files when log_dir is
    set); uvicorn's own access log is off."""
    handler = logging.StreamHandler(sys.stdout)
    handler.setFormatter(JsonFormatter())
    handler.addFilter(SecretMaskingFilter())
    handlers: list[logging.Handler] = [handler]
    if log_dir is not None:
        handlers.append(file_handler(log_dir, keep_days))
    root = logging.getLogger()
    root.handlers[:] = handlers
    root.setLevel(level)
    for name in ("uvicorn", "uvicorn.error"):
        logger = logging.getLogger(name)
        logger.handlers[:] = []
        logger.propagate = True
    access = logging.getLogger("uvicorn.access")
    access.handlers[:] = []
    access.propagate = False
    access.disabled = True

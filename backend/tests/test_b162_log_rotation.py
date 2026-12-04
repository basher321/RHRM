"""b162: the log handler writes JSON lines (masked) to the configured folder and rotates,
keeping the configured number of old files."""

import json
import logging
import re
import time
from pathlib import Path

from app.logging_setup import LOG_FILE_NAME, file_handler


def test_log_rotation(tmp_path: Path) -> None:
    folder = tmp_path / "logs"
    handler = file_handler(folder, keep_days=2)
    logger = logging.getLogger("rakub.b162")
    logger.addHandler(handler)
    logger.setLevel(logging.INFO)
    logger.propagate = False
    try:
        logger.info("first day password=hunter2", extra={"request_id": "r1"})
        handler.flush()
        current = folder / LOG_FILE_NAME
        line = json.loads(current.read_text(encoding="utf-8").splitlines()[0])
        assert line["request_id"] == "r1" and "hunter2" not in line["message"]

        # Three midnights pass (the rotated file is named after the day it covers).
        for days_ago in (3, 2, 1):
            handler.rolloverAt = int(time.time()) - (days_ago - 1) * 86400
            handler.doRollover()
            logger.info("after rollover %s", days_ago)
            handler.flush()
        assert current.is_file()
        rotated = sorted(p.name for p in folder.iterdir() if p.name != LOG_FILE_NAME)
        # keep_days = 2: only the two newest rotated files are kept.
        assert len(rotated) == 2, rotated
        assert all(re.fullmatch(re.escape(LOG_FILE_NAME) + r"\.\d{4}-\d{2}-\d{2}", n) for n in rotated)
    finally:
        logger.removeHandler(handler)
        handler.close()
    assert handler.backupCount == 2 and handler.when == "MIDNIGHT"

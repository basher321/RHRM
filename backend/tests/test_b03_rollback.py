"""b03: an exception inside db.transaction rolls back an insert into a table rakub_app can
write (hr.system_parameters)."""

import uuid

import pytest

from app.db import Database, execute, fetch_val
from tests.conftest import make_context

_INSERT = (
    "INSERT INTO hr.system_parameters"
    " (param_key, category, value_type, param_value, effective_from, description_en)"
    " VALUES (%s, 'system', 'text', 'b03', DATE '2000-01-01', 'b03 rollback test')"
)
_COUNT = "SELECT count(*) FROM hr.system_parameters WHERE param_key = %s"


class _Boom(Exception):
    pass


async def test_exception_rolls_back(db: Database) -> None:
    key = f"b03_rollback_{uuid.uuid4().hex}"

    with pytest.raises(_Boom):
        async with db.transaction(make_context()) as conn:
            assert await execute(conn, _INSERT, (key,)) == 1
            assert await fetch_val(conn, _COUNT, (key,)) == 1
            raise _Boom

    async with db.transaction(make_context()) as conn:
        assert await fetch_val(conn, _COUNT, (key,)) == 0

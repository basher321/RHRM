"""b02: set_config values are visible inside a transaction and are gone on the same pooled
connection afterwards."""

import uuid

from app.config import Settings
from app.db import Database, fetch_one, fetch_val
from tests.conftest import TEST_ENC_KEY, make_context

_READ_CONTEXT = (
    "SELECT current_setting('app.user_id', true) AS user_id,"
    " current_setting('app.client_ip', true) AS client_ip,"
    " current_setting('app.request_id', true) AS request_id,"
    " current_setting('app.enc_key', true) AS enc_key,"
    " pg_backend_pid() AS pid"
)


async def test_context_is_local_to_the_transaction(settings: Settings) -> None:
    # One connection only, so the second use is certainly the same pooled connection.
    single = Database(settings.model_copy(update={"db_pool_min": 1, "db_pool_max": 1}))
    await single.open()
    try:
        await single.pool.wait(timeout=10)
        ctx = make_context(user_id=uuid.uuid4())

        async with single.transaction(ctx, need_enc_key=True) as conn:
            inside = await fetch_one(conn, _READ_CONTEXT)
            assert await fetch_val(conn, "SELECT current_setting('app.request_id')") == ctx.request_id
        assert inside is not None
        assert inside["user_id"] == str(ctx.user_id)
        assert inside["client_ip"] == ctx.client_ip
        assert inside["request_id"] == ctx.request_id
        assert inside["enc_key"] == TEST_ENC_KEY

        # The same connection outside any request transaction: nothing is left.
        async with single.pool.connection() as conn:
            after = await fetch_one(conn, _READ_CONTEXT)
            timezone = await fetch_val(conn, "SELECT current_setting('TimeZone')")
            app_name = await fetch_val(conn, "SELECT current_setting('application_name')")
        assert after is not None
        assert after["pid"] == inside["pid"]
        for name in ("user_id", "client_ip", "request_id", "enc_key"):
            assert after[name] in (None, ""), f"app.{name} survived on the pooled connection"
        assert timezone == "Asia/Dhaka"
        assert app_name == "rakub-backend"

        # A new request on the same connection sees only its own context.
        ctx2 = make_context()
        async with single.transaction(ctx2) as conn:
            again = await fetch_one(conn, _READ_CONTEXT)
        assert again is not None
        assert again["pid"] == inside["pid"]
        assert again["request_id"] == ctx2.request_id
        assert again["user_id"] == ""
        assert again["enc_key"] in (None, "")
    finally:
        await single.close()

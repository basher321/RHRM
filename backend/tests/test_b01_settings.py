"""b01: a missing or bad setting fails with a message that names the variable, never its
value; secrets do not appear in repr(settings)."""

import pytest

from app.config import Settings, SettingsError, load_settings

DUMMY_PASSWORD = "Dummy-Db-Pass-b01"
DUMMY_KEY = "dummy-enc-key-b01-" + "x" * 20
DUMMY_SESSION_SECRET = "dummy-session-secret-b01-" + "y" * 20


def test_missing_db_dsn_names_the_variable(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv("RAKUB_DB_DSN", raising=False)
    with pytest.raises(SettingsError) as info:
        load_settings(_env_file=None)
    assert "RAKUB_DB_DSN" in str(info.value)


def test_bad_enc_key_names_the_variable_not_the_value() -> None:
    short_key = "short-dummy-key-b01"
    with pytest.raises(SettingsError) as info:
        load_settings(
            _env_file=None,
            env="production",
            db_dsn=f"postgresql://rakub_app:{DUMMY_PASSWORD}@localhost/rakub_hr_dev",
            enc_key=short_key,
            session_secret=DUMMY_SESSION_SECRET,
        )
    message = str(info.value)
    assert "RAKUB_ENC_KEY" in message
    assert short_key not in message
    assert DUMMY_PASSWORD not in message


def test_enc_key_required_in_production() -> None:
    with pytest.raises(SettingsError) as info:
        load_settings(
            _env_file=None,
            env="production",
            db_dsn="postgresql://rakub_app@localhost/x",
            session_secret=DUMMY_SESSION_SECRET,
        )
    assert "RAKUB_ENC_KEY" in str(info.value)


def test_secrets_not_in_repr() -> None:
    settings = Settings(
        _env_file=None,  # type: ignore[call-arg]
        db_dsn=f"postgresql://rakub_app:{DUMMY_PASSWORD}@localhost/rakub_hr_dev",
        enc_key=DUMMY_KEY,
        session_secret=DUMMY_SESSION_SECRET,
    )
    shown = repr(settings) + str(settings) + str(settings.model_dump())
    assert DUMMY_PASSWORD not in shown
    assert DUMMY_KEY not in shown
    assert DUMMY_SESSION_SECRET not in shown
    assert settings.require_https is False  # development default

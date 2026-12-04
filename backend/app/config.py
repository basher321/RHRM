"""Settings from environment variables with the prefix RAKUB_ (pydantic-settings).

Values come from the process environment, then the project .env (repository root) and
backend/.env. Secrets are SecretStr: they never appear in repr(), logs or responses.

Session timeouts and password rules are NOT settings: they are read from
hr.system_parameters (session_timeout_minutes, session_absolute_hours,
password_min_length, password_expiry_days, password_history_count).
"""

from pathlib import Path
from typing import Literal, Self

from pydantic import Field, SecretStr, ValidationError, field_validator, model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict

BACKEND_DIR = Path(__file__).resolve().parents[1]
REPO_DIR = BACKEND_DIR.parent
ENV_PREFIX = "RAKUB_"
ENV_FILES = (REPO_DIR / ".env", BACKEND_DIR / ".env")
MIN_ENC_KEY_LENGTH = 32
MIN_SESSION_SECRET_LENGTH = 32


class SettingsError(RuntimeError):
    """A required setting is missing or invalid. The message names variables, never values."""


class Settings(BaseSettings):
    model_config = SettingsConfigDict(
        env_prefix=ENV_PREFIX,
        env_file=ENV_FILES,
        env_file_encoding="utf-8",
        extra="ignore",
        hide_input_in_errors=True,
    )

    env: Literal["development", "test", "production"] = "development"
    db_dsn: SecretStr
    db_pool_min: int = Field(default=2, ge=1)
    db_pool_max: int = Field(default=20, ge=1)
    db_statement_timeout_ms: int = Field(default=30000, ge=0)
    enc_key: SecretStr | None = None
    # HMAC key for CSRF tokens (security/csrf.py). Required in every environment.
    session_secret: SecretStr
    cookie_name: str = Field(default="rakub_session", pattern=r"^[A-Za-z0-9_-]{1,64}$")
    cookie_secure: bool | None = None  # default: true in production
    # argon2id parameters (security/passwords.py); memory_cost is in KiB.
    argon2_time_cost: int = Field(default=3, ge=1)
    argon2_memory_cost: int = Field(default=65536, ge=8192)
    argon2_parallelism: int = Field(default=2, ge=1)
    cors_origins: list[str] = Field(default_factory=list)
    require_https: bool | None = None
    log_level: Literal["DEBUG", "INFO", "WARNING", "ERROR", "CRITICAL"] = "INFO"
    app_version: str = "0.1.0"
    db_dir: Path = REPO_DIR / "db"
    # Uploaded documents (spec 33 E). The folder must be outside the project and any web
    # root, and writable; app/files.py checks it when the application starts.
    file_store_dir: Path | None = None
    # hr.documents allows at most 10 MB (10,485,760 bytes); a smaller limit may be set.
    max_upload_bytes: int = Field(default=10_485_760, ge=1, le=10_485_760)
    # Report files (spec 41): background workers, and e-mail of report files. Without
    # RAKUB_SMTP_HOST, e-mail requests answer 503 'email_not_configured'.
    report_workers: int = Field(default=4, ge=1, le=16)
    smtp_host: str | None = None
    smtp_port: int = Field(default=587, ge=1, le=65535)
    smtp_user: str | None = None
    smtp_password: SecretStr | None = None
    smtp_from: str = "hrms@rakub.org.bd"
    smtp_use_tls: bool = True
    # Rotating log files (spec 42): when set, JSON log lines also go to
    # <log_dir>/rakub.log, rotated at midnight and kept for log_keep_days files.
    log_dir: Path | None = None
    log_keep_days: int = Field(default=30, ge=1, le=3650)
    # Single sign-on (spec 42 E), off by default. iis_windows: IIS forwards the Windows
    # user in X-Remote-User together with X-SSO-Proxy-Secret = sso_proxy_secret.
    # ldap: users with auth_source sso / both sign in with their domain password (LDAPS).
    sso_mode: Literal["off", "iis_windows", "ldap"] = "off"
    sso_proxy_secret: SecretStr | None = None
    ldap_url: str | None = None  # e.g. ldaps://dc1.rakub.local:636
    ldap_domain: str | None = None  # NetBIOS domain, e.g. RAKUB
    ldap_timeout_seconds: int = Field(default=10, ge=1, le=60)

    @field_validator("enc_key", mode="before")
    @classmethod
    def _empty_key_is_none(cls, value: object) -> object:
        if isinstance(value, str) and value.strip() == "":
            return None
        return value

    @field_validator("log_level", mode="before")
    @classmethod
    def _upper_log_level(cls, value: object) -> object:
        return value.upper() if isinstance(value, str) else value

    @model_validator(mode="after")
    def _check_rules(self) -> Self:
        if self.db_pool_max < self.db_pool_min:
            raise ValueError("RAKUB_DB_POOL_MAX must be at least RAKUB_DB_POOL_MIN")
        if self.enc_key is None:
            if self.env == "production":
                raise ValueError("RAKUB_ENC_KEY is required in production")
        elif len(self.enc_key.get_secret_value()) < MIN_ENC_KEY_LENGTH:
            raise ValueError(f"RAKUB_ENC_KEY must be at least {MIN_ENC_KEY_LENGTH} characters")
        if len(self.session_secret.get_secret_value()) < MIN_SESSION_SECRET_LENGTH:
            raise ValueError(f"RAKUB_SESSION_SECRET must be at least {MIN_SESSION_SECRET_LENGTH} characters")
        if self.sso_mode == "iis_windows":
            secret = self.sso_proxy_secret.get_secret_value() if self.sso_proxy_secret else ""
            if len(secret) < MIN_SESSION_SECRET_LENGTH:
                raise ValueError(
                    f"RAKUB_SSO_PROXY_SECRET of at least {MIN_SESSION_SECRET_LENGTH} characters is required"
                    " when RAKUB_SSO_MODE is iis_windows"
                )
        if self.sso_mode == "ldap":
            if not self.ldap_url or not self.ldap_url.lower().startswith("ldaps://"):
                raise ValueError("RAKUB_LDAP_URL (ldaps://...) is required when RAKUB_SSO_MODE is ldap")
            if not self.ldap_domain:
                raise ValueError("RAKUB_LDAP_DOMAIN is required when RAKUB_SSO_MODE is ldap")
        if self.require_https is None:
            self.require_https = self.env == "production"
        if self.cookie_secure is None:
            self.cookie_secure = self.env == "production"
        return self


def _describe(exc: ValidationError) -> str:
    """Names the variables that failed, without ever showing their values."""
    problems: list[str] = []
    for error in exc.errors(include_input=False, include_url=False):
        loc = error.get("loc") or ()
        if not loc:
            # Raised by _check_rules: the message already names the variable.
            problems.append(str(error.get("msg", "")).removeprefix("Value error, "))
            continue
        name = ENV_PREFIX + str(loc[0]).upper()
        if error.get("type") == "missing":
            problems.append(f"{name} is required")
        else:
            problems.append(f"{name} is invalid: {error.get('msg', '')}")
    return "Configuration error: " + "; ".join(problems)


def load_settings(**overrides: object) -> Settings:
    """Builds the settings; raises SettingsError with a clear, value-free message."""
    try:
        return Settings(**overrides)  # type: ignore[arg-type]
    except ValidationError as exc:
        raise SettingsError(_describe(exc)) from None


class OpsSettings(BaseSettings):
    """Settings of the backup tool and the owner-only health job (spec 42 C). Read from the
    environment and .env only - never from the database, so they work when the database
    is unhealthy. RAKUB_BACKUP_DB_DSN names rakub_owner without a password: the password
    comes from pgpass.conf and is never stored in .env."""

    model_config = SettingsConfigDict(
        env_prefix=ENV_PREFIX,
        env_file=ENV_FILES,
        env_file_encoding="utf-8",
        extra="ignore",
        hide_input_in_errors=True,
    )

    backup_dir: Path | None = None
    backup_db_dsn: SecretStr | None = None
    pg_bin: Path | None = None
    file_store_dir: Path | None = None
    backup_keep_daily: int = Field(default=14, ge=1)
    backup_keep_weekly: int = Field(default=8, ge=1)
    backup_keep_monthly: int = Field(default=12, ge=1)
    backup_keep_manual: int = Field(default=10, ge=1)


def load_ops_settings(**overrides: object) -> OpsSettings:
    try:
        return OpsSettings(**overrides)  # type: ignore[arg-type]
    except ValidationError as exc:
        raise SettingsError(_describe(exc)) from None

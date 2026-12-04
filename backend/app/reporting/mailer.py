"""E-mail of report files (spec 41 E). Recipients must be a registered user's e-mail or end
with one of the report_email_domains parameter; the file is attached up to 15 MB, otherwise
the message asks the reader to download it from the system. The SMTP password is a secret
setting and is never logged."""

import asyncio
import smtplib
import ssl
from email.message import EmailMessage
from typing import Any

from psycopg import AsyncConnection

from app.config import Settings
from app.db import fetch_val
from app.errors import AppError

MAX_ATTACHMENT_BYTES = 15 * 1024 * 1024


def configured(settings: Settings) -> None:
    if not settings.smtp_host:
        raise AppError(503, "email_not_configured", "E-mail is not set up on this server.")


async def check_recipients(conn: AsyncConnection[Any], to: list[str]) -> list[str]:
    domains_text = await fetch_val(conn, "SELECT hr.param('report_email_domains')") or ""
    domains = [d.strip().lower().lstrip("@") for d in str(domains_text).split(",") if d.strip()]
    clean: list[str] = []
    for raw in to:
        addr = raw.strip()
        lower = addr.lower()
        if "@" not in lower or len(addr) > 254:
            raise AppError(422, "recipient_not_allowed", f"'{addr}' is not an e-mail address.", {"to": addr})
        registered = await fetch_val(
            conn,
            "SELECT EXISTS (SELECT 1 FROM hr.app_users WHERE lower(email) = %s AND status = 'active')",
            (lower,),
        )
        if not registered and not any(lower.endswith("@" + d) for d in domains):
            raise AppError(
                422,
                "recipient_not_allowed",
                f"Report files can be sent only to the bank's addresses; '{addr}' is not allowed.",
                {"to": addr},
            )
        clean.append(addr)
    if not clean:
        raise AppError(422, "recipient_not_allowed", "Give at least one recipient.")
    return clean


def _send(settings: Settings, msg: EmailMessage) -> None:
    host = settings.smtp_host or ""
    with smtplib.SMTP(host, settings.smtp_port, timeout=30) as smtp:
        if settings.smtp_use_tls:
            smtp.starttls(context=ssl.create_default_context())
        if settings.smtp_user and settings.smtp_password is not None:
            smtp.login(settings.smtp_user, settings.smtp_password.get_secret_value())
        smtp.send_message(msg)


async def send_file(
    settings: Settings,
    to: list[str],
    subject: str,
    message: str,
    file_name: str,
    mime_type: str,
    content: bytes,
) -> None:
    configured(settings)
    msg = EmailMessage()
    msg["From"] = settings.smtp_from
    msg["To"] = ", ".join(to)
    msg["Subject"] = subject
    if len(content) > MAX_ATTACHMENT_BYTES:
        msg.set_content(message + "\n\nThe file is larger than 15 MB: please download it from the HR system.")
    else:
        msg.set_content(message)
        maintype, _, subtype = mime_type.partition("/")
        msg.add_attachment(content, maintype=maintype, subtype=subtype or "octet-stream", filename=file_name)
    await asyncio.to_thread(_send, settings, msg)

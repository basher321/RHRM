"""b146: with a fake SMTP server, an allowed recipient gets the report as an attachment; a
recipient outside the bank's domains gives 422; without an SMTP host e-mail gives 503."""

import asyncio
from typing import Any

from tests.conftest import AuthEnv
from tests.test_b137_catalogue import BLOOD, RUN, finished, report_env


class FakeSmtp:
    """A minimal SMTP server that keeps each message's data."""

    def __init__(self) -> None:
        self.messages: list[bytes] = []
        self.server: asyncio.Server | None = None

    async def handle(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        def say(line: str) -> None:
            writer.write((line + "\r\n").encode())

        say("220 fake")
        await writer.drain()
        while True:
            line = await reader.readline()
            if not line:
                break
            cmd = line.decode(errors="replace").strip().upper()
            if cmd.startswith(("EHLO", "HELO")):
                say("250 fake")
            elif cmd.startswith("DATA"):
                say("354 go")
                await writer.drain()
                data = b""
                while True:
                    chunk = await reader.readline()
                    if chunk in (b".\r\n", b""):
                        break
                    data += chunk
                self.messages.append(data)
                say("250 queued")
            elif cmd.startswith("QUIT"):
                say("221 bye")
                await writer.drain()
                break
            else:
                say("250 ok")
            await writer.drain()
        writer.close()

    async def start(self) -> int:
        self.server = await asyncio.start_server(self.handle, "127.0.0.1", 0)
        return int(self.server.sockets[0].getsockname()[1])

    async def stop(self) -> None:
        if self.server is not None:
            self.server.close()
            await self.server.wait_closed()


async def test_email(auth_env: AuthEnv) -> None:
    offices, headers = await report_env(auth_env, "B146")
    client = auth_env.client
    settings: Any = auth_env.app.state.settings
    body = {"params": {"office": str(offices["division"])}, "format": "csv"}

    settings.smtp_host = None
    r = await client.post(
        RUN.format(code=BLOOD), json={**body, "email_to": ["hr@rakub.org.bd"]}, headers=headers
    )
    assert r.status_code == 503 and r.json()["error"]["code"] == "email_not_configured"

    smtp = FakeSmtp()
    port = await smtp.start()
    saved = (settings.smtp_port, settings.smtp_use_tls)
    settings.smtp_host, settings.smtp_port, settings.smtp_use_tls = "127.0.0.1", port, False
    try:
        r = await client.post(
            RUN.format(code=BLOOD), json={**body, "email_to": ["someone@gmail.com"]}, headers=headers
        )
        assert r.status_code == 422 and r.json()["error"]["code"] == "recipient_not_allowed"

        r = await client.post(
            RUN.format(code=BLOOD), json={**body, "email_to": ["hr@rakub.org.bd"]}, headers=headers
        )
        assert r.status_code == 202, r.text
        run = await finished(auth_env, headers, r.json()["run_id"])
        assert run["status"] == "done", run
        assert len(smtp.messages) == 1
        message = smtp.messages[0].decode(errors="replace")
        assert "hr@rakub.org.bd" in message and "Content-Disposition: attachment" in message
        assert ".csv" in message

        # A done run can be e-mailed again.
        r = await client.post(
            f"/api/v1/report-runs/{run['id']}/email", json={"to": ["hr@rakub.org.bd"]}, headers=headers
        )
        assert r.status_code == 200, r.text
        assert len(smtp.messages) == 2
    finally:
        settings.smtp_host = None
        settings.smtp_port, settings.smtp_use_tls = saved
        await smtp.stop()

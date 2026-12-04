"""PDF output (spec 41 C): the report's HTML printed by headless Chromium (Playwright),
A4, with the stamp and 'Page x of y' in the footer of every page.

psycopg's async driver needs the selector event loop on Windows, which cannot start
processes, so Chromium lives in its own thread with its own event loop (a Proactor loop on
Windows). One browser is started on first use and shared; each PDF uses its own page, and
several PDFs can render at the same time. Chromium must be installed once on the server:
.venv\\Scripts\\python.exe -m playwright install chromium (an offline installer copy works)."""

import asyncio
import sys
import threading
from collections.abc import Coroutine
from concurrent.futures import Future
from html import escape
from typing import Any, TypeVar

from app.errors import AppError

T = TypeVar("T")


class _PdfThread:
    def __init__(self) -> None:
        self.loop: asyncio.AbstractEventLoop | None = None
        self.thread: threading.Thread | None = None
        self.started = threading.Event()
        self.pw: Any = None
        self.browser: Any = None
        self.lock: asyncio.Lock | None = None

    def _main(self) -> None:
        loop = asyncio.ProactorEventLoop() if sys.platform == "win32" else asyncio.new_event_loop()  # type: ignore[attr-defined]
        asyncio.set_event_loop(loop)
        self.loop = loop
        self.lock = asyncio.Lock()
        self.started.set()
        loop.run_forever()
        loop.close()

    def ensure(self) -> asyncio.AbstractEventLoop:
        if self.thread is None or not self.thread.is_alive():
            self.started.clear()
            self.thread = threading.Thread(target=self._main, name="pdf-renderer", daemon=True)
            self.thread.start()
            self.started.wait(10)
        assert self.loop is not None  # noqa: S101
        return self.loop

    async def call(self, coro: Coroutine[Any, Any, T]) -> T:
        fut: Future[T] = asyncio.run_coroutine_threadsafe(coro, self.ensure())
        return await asyncio.wrap_future(fut)

    async def browser_(self) -> Any:  # runs in the PDF thread
        assert self.lock is not None  # noqa: S101
        async with self.lock:
            if self.browser is not None and self.browser.is_connected():
                return self.browser
            from playwright.async_api import async_playwright  # noqa: PLC0415

            if self.pw is None:
                self.pw = await async_playwright().start()
            try:
                self.browser = await self.pw.chromium.launch(headless=True)
            except Exception:  # noqa: BLE001 - the browser is missing or cannot start
                raise AppError(
                    503,
                    "pdf_not_available",
                    "PDF output needs the Chromium browser on the server (playwright install chromium).",
                ) from None
            return self.browser

    async def render(self, html: str, footer: str, landscape: bool) -> bytes:  # runs in the PDF thread
        browser = await self.browser_()
        page = await browser.new_page()
        try:
            await page.set_content(html, wait_until="load")
            await page.evaluate("document.fonts.ready")
            return bytes(
                await page.pdf(
                    format="A4",
                    landscape=landscape,
                    print_background=True,
                    display_header_footer=True,
                    header_template="<span></span>",
                    footer_template=footer,
                    margin={"top": "12mm", "bottom": "16mm", "left": "10mm", "right": "10mm"},
                )
            )
        finally:
            await page.close()

    async def stop(self) -> None:  # runs in the PDF thread
        if self.browser is not None:
            await self.browser.close()
            self.browser = None
        if self.pw is not None:
            await self.pw.stop()
            self.pw = None


_PDF = _PdfThread()


def _footer(stamp_text: str) -> str:
    return (
        '<div style="font-size:7.5px;width:100%;padding:0 10mm;color:#555;font-family:Arial,sans-serif;'
        'display:flex;justify-content:space-between">'
        f"<span>{escape(stamp_text)}</span>"
        '<span>Page <span class="pageNumber"></span> of <span class="totalPages"></span></span></div>'
    )


async def html_to_pdf(html: str, stamp_text: str, *, landscape: bool = False) -> bytes:
    return await _PDF.call(_PDF.render(html, _footer(stamp_text), landscape))


async def close() -> None:
    """Stops the browser and its thread (application shutdown)."""
    if _PDF.thread is None or not _PDF.thread.is_alive() or _PDF.loop is None:
        return
    await _PDF.call(_PDF.stop())
    _PDF.loop.call_soon_threadsafe(_PDF.loop.stop)
    _PDF.thread.join(5)
    _PDF.thread = None

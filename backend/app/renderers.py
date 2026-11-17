"""JSON by default; XML when the request's Accept header prefers it.

XmlRendererMiddleware converts every JSON response - route results and error bodies
alike - so routers never need to know about XML. The document has the root element
<response>; dict keys become elements (made XML-safe), list entries become repeated
<item> elements, null is an empty element with nil="true".
"""

import json
import re
import xml.etree.ElementTree as ET
from typing import Any

from starlette.datastructures import Headers, MutableHeaders
from starlette.responses import JSONResponse, Response
from starlette.types import ASGIApp, Message, Receive, Scope, Send

XML_MEDIA_TYPE = "application/xml; charset=utf-8"
_XML_TYPES = frozenset({"application/xml", "text/xml"})
_SKIP_PATHS = ("/api/docs", "/api/openapi")
_INVALID_NAME_CHARS = re.compile(r"[^A-Za-z0-9_.-]")
_INVALID_XML_CHARS = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f]")


def prefers_xml(accept: str | None) -> bool:
    """True when application/xml (or text/xml) has a higher q than application/json."""
    if not accept:
        return False
    xml_q = 0.0
    json_q = 0.0
    for part in accept.split(","):
        media, _, params = part.partition(";")
        media = media.strip().lower()
        quality = 1.0
        for param in params.split(";"):
            key, _, value = param.partition("=")
            if key.strip().lower() == "q":
                try:
                    quality = float(value.strip())
                except ValueError:
                    quality = 0.0
        if media in _XML_TYPES:
            xml_q = max(xml_q, quality)
        elif media == "application/json":
            json_q = max(json_q, quality)
    return xml_q > 0 and xml_q > json_q


def xml_name(key: Any) -> str:
    """An XML-safe element name for a dict key."""
    name = _INVALID_NAME_CHARS.sub("_", str(key))
    if not name or not (name[0].isalpha() or name[0] == "_") or name.lower().startswith("xml"):
        name = "_" + name
    return name


def _fill(element: ET.Element, value: Any) -> None:
    if isinstance(value, dict):
        for key, item in value.items():
            _fill(ET.SubElement(element, xml_name(key)), item)
    elif isinstance(value, list | tuple):
        for item in value:
            _fill(ET.SubElement(element, "item"), item)
    elif value is None:
        element.set("nil", "true")
    elif isinstance(value, bool):
        element.text = "true" if value else "false"
    else:
        element.text = _INVALID_XML_CHARS.sub("", str(value))


def to_xml(data: Any) -> bytes:
    root = ET.Element("response")
    _fill(root, data)
    return ET.tostring(root, encoding="utf-8", xml_declaration=True)


def render(payload: Any, status_code: int, accept: str | None) -> Response:
    """A response in the format the client prefers (used where the middleware cannot run)."""
    if prefers_xml(accept):
        return Response(to_xml(payload), status_code=status_code, media_type=XML_MEDIA_TYPE)
    return JSONResponse(payload, status_code=status_code)


class XmlRendererMiddleware:
    """Turns JSON responses into XML for clients that prefer XML (pure ASGI)."""

    def __init__(self, app: ASGIApp) -> None:
        self.app = app

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if (
            scope["type"] != "http"
            or str(scope.get("path", "")).startswith(_SKIP_PATHS)
            or not prefers_xml(Headers(scope=scope).get("accept"))
        ):
            await self.app(scope, receive, send)
            return

        start: Message | None = None
        chunks: list[bytes] = []

        async def send_as_xml(message: Message) -> None:
            nonlocal start
            if message["type"] == "http.response.start":
                content_type = Headers(raw=message.get("headers", [])).get("content-type", "")
                if content_type.startswith("application/json"):
                    start = message  # hold until the whole body is here
                    return
                await send(message)
                return
            if start is None or message["type"] != "http.response.body":
                await send(message)
                return
            chunks.append(message.get("body", b""))
            if message.get("more_body", False):
                return
            body = b"".join(chunks)
            try:
                data = json.loads(body)
            except ValueError:
                data = None  # not JSON after all: the body is sent unchanged
            else:
                body = to_xml(data)
                headers = MutableHeaders(scope=start)
                headers["content-type"] = XML_MEDIA_TYPE
                headers["content-length"] = str(len(body))
            await send(start)
            await send({"type": "http.response.body", "body": body, "more_body": False})

        await self.app(scope, receive, send_as_xml)

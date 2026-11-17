"""b08: Accept: application/xml returns XML for /health and for an error; JSON stays the
default."""

import xml.etree.ElementTree as ET

import httpx

XML = {"Accept": "application/xml"}


async def test_health_as_xml(client: httpx.AsyncClient) -> None:
    response = await client.get("/api/v1/health", headers=XML)
    assert response.status_code == 200
    assert response.headers["content-type"].startswith("application/xml")
    root = ET.fromstring(response.content)  # noqa: S314 - our own response
    assert root.tag == "response"
    assert root.findtext("status") == "ok"
    assert root.findtext("version")


async def test_error_as_xml(client: httpx.AsyncClient) -> None:
    response = await client.get("/api/v1/no-such-route", headers=XML)
    assert response.status_code == 404
    assert response.headers["content-type"].startswith("application/xml")
    root = ET.fromstring(response.content)  # noqa: S314 - our own response
    assert root.tag == "response"
    assert root.findtext("error/code") == "not_found"
    assert root.findtext("error/request_id") == response.headers["X-Request-ID"]
    assert root.find("error/detail").get("nil") == "true"


async def test_json_is_the_default(client: httpx.AsyncClient) -> None:
    for accept in (None, "application/json", "*/*", "application/json, application/xml"):
        headers = {"Accept": accept} if accept else {}
        response = await client.get("/api/v1/health", headers=headers)
        assert response.headers["content-type"].startswith("application/json"), accept

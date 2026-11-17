"""b07: a valid incoming X-Request-ID is echoed; an invalid one is replaced by a new uuid."""

import uuid

import httpx


async def test_valid_request_id_is_echoed(client: httpx.AsyncClient) -> None:
    request_id = str(uuid.uuid4())
    response = await client.get("/api/v1/health", headers={"X-Request-ID": request_id})
    assert response.headers["X-Request-ID"] == request_id


async def test_invalid_request_id_is_replaced(client: httpx.AsyncClient) -> None:
    sent = "not-a-uuid; DROP TABLE x"
    response = await client.get("/api/v1/health", headers={"X-Request-ID": sent})
    returned = response.headers["X-Request-ID"]
    assert returned != sent
    assert str(uuid.UUID(returned)) == returned


async def test_request_id_on_errors(client: httpx.AsyncClient) -> None:
    request_id = str(uuid.uuid4())
    response = await client.get("/api/v1/no-such-route", headers={"X-Request-ID": request_id})
    assert response.status_code == 404
    assert response.headers["X-Request-ID"] == request_id
    assert response.json()["error"]["request_id"] == request_id

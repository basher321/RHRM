"""Self-service T.A. bills (spec 40 B): the signed-in employee's own bills only."""

import uuid
from typing import Annotated, Any

from fastapi import APIRouter, Body

from app.security.deps import CurrentUserDep
from app.services import salary_tax as svc

JsonBody = Annotated[dict[str, Any], Body()]
router = APIRouter(prefix="/api/v1/me/ta-bills", tags=["self-service: T.A. bills"])


@router.get("")
async def my_bills(auth: CurrentUserDep) -> list[dict[str, Any]]:
    return await svc.my_bills(auth.conn)


@router.post("", status_code=201)
async def create_bill(
    auth: CurrentUserDep,
    body: JsonBody,
) -> dict[str, Any]:
    """{purpose, training_nomination_id?, comments?, lines: [...]}: a draft for yourself."""
    return await svc.my_create_bill(auth.conn, body)


@router.patch("/{bill_id}")
async def update_bill(
    bill_id: uuid.UUID,
    auth: CurrentUserDep,
    body: JsonBody,
) -> dict[str, Any]:
    """Your own draft: purpose / comments, and lines to add."""
    return await svc.my_update_bill(auth.conn, bill_id, body)


@router.post("/{bill_id}/submit")
async def submit(
    bill_id: uuid.UUID,
    auth: CurrentUserDep,
    body: JsonBody,
) -> dict[str, Any]:
    return await svc.my_bill_step(auth.conn, bill_id, "submitted", body)


@router.post("/{bill_id}/withdraw")
async def withdraw(
    bill_id: uuid.UUID,
    auth: CurrentUserDep,
    body: JsonBody,
) -> dict[str, Any]:
    return await svc.my_bill_step(auth.conn, bill_id, "withdrawn", body)

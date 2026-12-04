"""Self-service income tax (spec 40 D): own profile (open year), certificate and history."""

from typing import Annotated, Any

from fastapi import APIRouter, Body

from app.security.deps import CurrentUserDep
from app.services import salary_tax as svc

JsonBody = Annotated[dict[str, Any], Body()]
router = APIRouter(prefix="/api/v1/me/tax", tags=["self-service: income tax"])


@router.get("/profile")
async def my_profile(fiscal_year: int, auth: CurrentUserDep) -> dict[str, Any]:
    return await svc.my_profile(auth.conn, fiscal_year)


@router.put("/profile")
async def save_my_profile(
    auth: CurrentUserDep,
    body: JsonBody,
) -> dict[str, Any]:
    return await svc.my_save_profile(auth.conn, body)


@router.get("/certificate")
async def my_certificate(fiscal_year: int, auth: CurrentUserDep) -> dict[str, Any]:
    return await svc.my_certificate(auth.conn, fiscal_year)


@router.get("/history")
async def my_history(fiscal_year: int, auth: CurrentUserDep) -> list[dict[str, Any]]:
    return await svc.my_history(auth.conn, fiscal_year)

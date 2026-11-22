"""Drop-down lookups: /api/v1/lookups/{name} (spec 33 H). Any signed-in user.

Answers may be cached by the browser for 5 minutes (Cache-Control: private,
max-age=300).
"""

import uuid
from typing import Any

from fastapi import APIRouter, Response

from app.security.deps import CurrentUserDep
from app.services import lookups

router = APIRouter(prefix="/api/v1/lookups", tags=["lookups"])

CACHE = "private, max-age=300"


@router.get("/{name}")
async def lookup(
    name: str,
    auth: CurrentUserDep,
    response: Response,
    division: uuid.UUID | None = None,
    district: uuid.UUID | None = None,
    level: str | None = None,
    parent: uuid.UUID | None = None,
    office: uuid.UUID | None = None,
    all: bool = False,  # the query parameter is called 'all' in the spec
) -> list[dict[str, Any]]:
    """designations, posts, employee_classes, employment_statuses, quota_types, religions,
    geo_divisions, geo_districts (?division), geo_thanas (?district), exam_levels,
    education_boards, offices (?level, ?parent, ?all), departments (?office)."""
    rows = await lookups.lookup(
        auth.conn,
        name,
        {
            "division": division,
            "district": district,
            "level": level,
            "parent": parent,
            "office": office,
            "all": all,
        },
    )
    response.headers["Cache-Control"] = CACHE
    return rows

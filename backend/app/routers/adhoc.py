"""Ad-hoc report builder (spec 41 F): datasets and their columns, preview, file runs, and
saved definitions (own, and shared ones the user may use). Every query is built and checked
by hr.run_adhoc_report / hr.adhoc_build_query in the database."""

import uuid
from typing import Any

from fastapi import APIRouter, BackgroundTasks, Request
from fastapi.responses import JSONResponse
from psycopg.types.json import Jsonb

from app.db import fetch_all, fetch_one, fetch_val
from app.errors import AppError
from app.reporting import runner as rr
from app.routers.reports import _recipients, reports_runner
from app.schemas.reports import AdhocIn, AdhocRunIn, SavedIn, SavedPatch, SavedRunIn
from app.security.deps import CurrentUserDep
from app.updating import apply_update, with_version

router = APIRouter(prefix="/api/v1/adhoc", tags=["ad-hoc reports"])
PREVIEW_ROWS = 50

_SAVED: str = (
    "SELECT s.id, s.name, s.definition, s.is_shared, s.owner_user_id, u.username AS owner_username,"
    " d.dataset_code, d.name_en AS dataset_name_en, s.created_at, s.updated_at"
    " FROM hr.saved_reports s JOIN hr.adhoc_datasets d ON d.id = s.dataset_id"
    " LEFT JOIN hr.app_users u ON u.id = s.owner_user_id"
)


async def _can_use(conn: Any) -> None:
    if not await fetch_val(conn, "SELECT hr.has_permission('adhoc_reports', 'view')"):
        raise AppError(
            403,
            "forbidden",
            "Ad-hoc reports need view on adhoc_reports.",
            {"resource": "adhoc_reports", "action": "view"},
        )


@router.get("/datasets")
async def datasets(auth: CurrentUserDep) -> list[dict[str, Any]]:
    await _can_use(auth.conn)
    return await fetch_all(
        auth.conn,
        "SELECT dataset_code, name_en, resource_code FROM hr.adhoc_datasets"
        " WHERE is_active AND hr.has_permission(resource_code, 'view') ORDER BY name_en",
    )


@router.get("/datasets/{dataset_code}/columns")
async def columns(dataset_code: str, auth: CurrentUserDep) -> list[dict[str, Any]]:
    await _can_use(auth.conn)
    return await fetch_all(
        auth.conn,
        "SELECT c.column_name, c.label_en, c.data_type, c.is_filterable, c.is_sortable"
        " FROM hr.adhoc_dataset_columns c JOIN hr.adhoc_datasets d ON d.id = c.dataset_id"
        " WHERE d.dataset_code = %s AND d.is_active AND hr.has_permission(d.resource_code, 'view')"
        " ORDER BY c.label_en",
        (dataset_code,),
    )


@router.post("/preview")
async def preview(body: AdhocIn, auth: CurrentUserDep) -> dict[str, Any]:
    """The first 50 rows with labels."""
    result = await rr.adhoc_result(auth.conn, body.dataset_code, body.definition)
    labels = await rr.adhoc_labels(auth.conn, body.dataset_code)
    cols = list(result.get("columns") or [])
    return {
        "columns": [{"name": c, "label": labels.get(c, c)} for c in cols],
        "rows": list(result.get("rows") or [])[:PREVIEW_ROWS],
        "row_count": result.get("row_count"),
        "truncated": result.get("truncated"),
    }


@router.post("/run", response_model=None)
async def run(
    body: AdhocRunIn, request: Request, background: BackgroundTasks, auth: CurrentUserDep
) -> JSONResponse:
    conn = auth.conn
    await rr.adhoc_result(conn, body.dataset_code, {**body.definition})  # checks the definition now
    to = await _recipients(request, conn, body.email_to)
    params = {"dataset": body.dataset_code, "definition": body.definition}
    run_id = await rr.queue(conn, report_code="r25q", params=params, fmt=body.format)
    job = rr.Job(
        run_id,
        auth.user_id,
        body.format,
        "Ad-hoc report",
        "adhoc",
        params={"dataset": body.dataset_code},
        dataset_code=body.dataset_code,
        definition=body.definition,
        email_to=to,
    )
    background.add_task(reports_runner(request).submit, job)
    return JSONResponse({"run_id": str(run_id), "status": "queued"}, status_code=202)


@router.get("/saved")
async def saved(auth: CurrentUserDep) -> list[dict[str, Any]]:
    """Own saved reports and shared ones the user may use (row-level security)."""
    rows = await fetch_all(auth.conn, _SAVED + " ORDER BY s.name")
    return [with_version(r) for r in rows]


async def _saved_one(conn: Any, saved_id: uuid.UUID) -> dict[str, Any]:
    row = await fetch_one(conn, _SAVED + " WHERE s.id = %s", (saved_id,))
    if row is None:
        raise AppError(404, "not_found", "The saved report was not found.")
    return with_version(row)


@router.post("/saved", status_code=201)
async def save(body: SavedIn, auth: CurrentUserDep) -> dict[str, Any]:
    conn = auth.conn
    await _can_use(conn)
    ds = await fetch_val(
        conn, "SELECT id FROM hr.adhoc_datasets WHERE dataset_code = %s AND is_active", (body.dataset_code,)
    )
    if ds is None:
        raise AppError(422, "invalid_input", f"Unknown dataset '{body.dataset_code}'.")
    new_id = await fetch_val(
        conn,
        "INSERT INTO hr.saved_reports (dataset_id, name, definition, is_shared)"
        " VALUES (%s, %s, %s, %s) RETURNING id",
        (ds, body.name.strip(), Jsonb(body.definition), body.is_shared),
    )
    return await _saved_one(conn, new_id)


@router.patch("/saved/{saved_id}")
async def update_saved(saved_id: uuid.UUID, body: SavedPatch, auth: CurrentUserDep) -> dict[str, Any]:
    changes: dict[str, Any] = {}
    if body.name is not None:
        changes["name"] = body.name.strip()
    if body.definition is not None:
        changes["definition"] = Jsonb(body.definition)
    if body.is_shared is not None:
        changes["is_shared"] = body.is_shared
    await apply_update(
        auth.conn,
        ("hr", "saved_reports"),
        saved_id,
        body.version,
        changes,
        {"name", "definition", "is_shared"},
    )
    return await _saved_one(auth.conn, saved_id)


@router.post("/saved/{saved_id}/run", response_model=None)
async def run_saved(
    saved_id: uuid.UUID, body: SavedRunIn, request: Request, background: BackgroundTasks, auth: CurrentUserDep
) -> JSONResponse:
    conn = auth.conn
    s = await _saved_one(conn, saved_id)
    to = await _recipients(request, conn, body.email_to)
    run_id = await rr.queue(conn, saved_id=saved_id, params={"saved_report": s["name"]}, fmt=body.format)
    job = rr.Job(
        run_id,
        auth.user_id,
        body.format,
        str(s["name"]),
        "saved",
        params={"saved_report": s["name"]},
        dataset_code=s["dataset_code"],
        definition=s["definition"],
        saved_id=saved_id,
        email_to=to,
    )
    background.add_task(reports_runner(request).submit, job)
    return JSONResponse({"run_id": str(run_id), "status": "queued"}, status_code=202)

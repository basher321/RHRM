"""Menu builder, personal shortcuts and field help (spec 32 D).

  /api/v1/admin/menus        masters 'view' / 'edit' (admin menu builder)
  /api/v1/me/shortcuts       any signed-in user, own list only
  /api/v1/field-help         any signed-in user
  /api/v1/admin/field-help   masters 'edit'
"""

import uuid
from typing import Annotated, Any

from fastapi import APIRouter, Depends, Query
from fastapi.responses import JSONResponse

from app.approvals import run_or_request
from app.schemas.common import UpdateArgs, changes_of
from app.schemas.menus import FieldHelpList, MenuCreate, MenuPatch, ShortcutList
from app.security.deps import AuthContext, CurrentUserDep, require
from app.services import menus
from app.updating import check_fields

router = APIRouter(prefix="/api/v1", tags=["admin: menus"])

MastersView = Annotated[AuthContext, Depends(require("masters", "view"))]
MastersEdit = Annotated[AuthContext, Depends(require("masters", "edit"))]


@router.get("/admin/menus")
async def menu_tree(auth: MastersView) -> list[dict[str, Any]]:
    """Every menu item (active or not) as a tree."""
    return await menus.menu_tree(auth.conn)


@router.post("/admin/menus", status_code=201, response_model=None)
async def create_menu(body: MenuCreate, auth: MastersEdit) -> JSONResponse:
    return await run_or_request(auth, "masters", "create", "menus.create", body, status_code=201)


@router.patch("/admin/menus/{menu_id}", response_model=None)
async def update_menu(menu_id: uuid.UUID, body: MenuPatch, auth: MastersEdit) -> JSONResponse:
    changes = changes_of(body)
    check_fields(changes, menus.MENU_EDITABLE)
    args = UpdateArgs(id=menu_id, version=body.version, changes=changes)
    return await run_or_request(auth, "masters", "edit", "menus.update", args, record_id=menu_id)


@router.get("/me/shortcuts")
async def my_shortcuts(auth: CurrentUserDep) -> list[dict[str, Any]]:
    return await menus.my_shortcuts(auth.conn)


@router.put("/me/shortcuts")
async def save_shortcuts(body: ShortcutList, auth: CurrentUserDep) -> list[dict[str, Any]]:
    """Adds or updates the items sent (no approval: personal settings). Items not sent are
    kept - removing a shortcut is not possible in this step (no DELETE, see CLAUDE.md)."""
    return await menus.save_shortcuts(auth.conn, body)


@router.get("/field-help")
async def field_help(
    auth: CurrentUserDep, screen: Annotated[str, Query(min_length=1, max_length=100)]
) -> list[dict[str, Any]]:
    """Help texts of one screen, one per field."""
    return await menus.field_help(auth.conn, screen)


@router.put("/admin/field-help", response_model=None)
async def save_field_help(body: FieldHelpList, auth: MastersEdit) -> JSONResponse:
    """Adds or replaces the help text of each (screen_code, field_name) sent."""
    return await run_or_request(auth, "masters", "edit", "field_help.upsert", body)

"""Data upload (Settings > Data Upload): the staff already serving, from a CSV or Excel
file. commit=false (default) checks every row and changes nothing; commit=true imports all
rows or none, or files an approval request when a rule asks for one."""

from typing import Annotated

from fastapi import APIRouter, Depends, UploadFile
from fastapi.responses import JSONResponse

from app.approvals import respond, run_or_request
from app.importing import read_table, rows_to_args
from app.schemas.common import ImportArgs
from app.security.deps import AuthContext, require
from app.services import employee_import

router = APIRouter(prefix="/api/v1", tags=["data upload"])

Create = Annotated[AuthContext, Depends(require("employee_records", "create"))]


@router.post("/admin/employees/import", response_model=None)
async def import_employees(auth: Create, file: UploadFile, commit: bool = False) -> JSONResponse:
    """Columns: see employee_import.EMPLOYEE_CSV_COLUMNS (header row required)."""
    rows = await read_table(file, employee_import.EMPLOYEE_CSV_COLUMNS)
    if not commit:
        return respond(await employee_import.import_employees(auth.conn, rows, commit=False))
    return await run_or_request(
        auth, "employee_records", "create", "employees.import", ImportArgs(rows=rows_to_args(rows))
    )

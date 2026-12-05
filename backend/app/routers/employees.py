"""Employee record: /api/v1/employees, /api/v1/employee-quotas (spec 33 B, C, F, G).
Resource 'employee_records'; field rules (app/fields.py) decide what is seen and edited.

NID / E-TIN: the encryption key is set only for the transaction of those requests
(EncKeyDep below). The value travels only as a bound parameter; it is never logged and
never returned, except by /reveal, whose answer is marked Cache-Control: no-store.
"""

import uuid
from collections.abc import AsyncIterator
from typing import Annotated, Any

from fastapi import APIRouter, Depends, Request, Response

from app.context import CtxDep
from app.db import DbDep, NotAuthenticatedError, fetch_val
from app.errors import AppError
from app.fields import load_rules
from app.schemas.common import changes_of
from app.schemas.employees import (
    AddressChange,
    DocumentRef,
    EmployeeCreate,
    EmployeePatch,
    NameChange,
    QuotaIn,
    QuotaPatch,
    RevealIn,
    SecretIn,
)
from app.schemas.pds import PdsDetailsIn, PdsSecretIn
from app.security.deps import AuthContext, require
from app.security.sessions import read_token, token_hash
from app.services import employees, pds

router = APIRouter(prefix="/api/v1", tags=["employees"])

View = Annotated[AuthContext, Depends(require("employee_records", "view"))]
Create = Annotated[AuthContext, Depends(require("employee_records", "create"))]
Edit = Annotated[AuthContext, Depends(require("employee_records", "edit"))]
PayView = Annotated[AuthContext, Depends(require("pay_fixation", "view"))]
EmployeeId = uuid.UUID
NO_STORE = "no-store"


async def _enc_session(request: Request, ctx: CtxDep, db: DbDep) -> AsyncIterator[AuthContext]:
    """Like the normal session dependency, but the transaction also carries app.enc_key
    (Database.session_transaction(need_enc_key=True)); 500 'enc_key_not_configured' when
    the server has no key."""
    found = read_token(request, request.app.state.settings.cookie_name)
    if found is None:
        raise NotAuthenticatedError()
    token, source = found
    hashed = token_hash(token)
    async with db.session_transaction(ctx, hashed, need_enc_key=True) as (conn, row):
        if row["must_change_password"] or row["password_expired"]:
            raise AppError(
                403,
                "password_change_required",
                "Change your password before continuing.",
                {
                    "must_change_password": row["must_change_password"],
                    "password_expired": row["password_expired"],
                },
            )
        yield AuthContext(
            conn=conn,
            user_id=row["user_id"],
            session_id=row["session_id"],
            token_hash=hashed,
            source=source,
            must_change_password=row["must_change_password"],
            password_expired=row["password_expired"],
            idle_expires_at=row["idle_expires_at"],
            absolute_expires_at=row["absolute_expires_at"],
        )


EncKeyDep = Annotated[AuthContext, Depends(_enc_session, scope="function")]


async def _require(auth: AuthContext, action: str) -> None:
    if not await fetch_val(auth.conn, "SELECT hr.has_permission('employee_records', %s)", (action,)):
        raise AppError(
            403,
            "forbidden",
            f"You do not have '{action}' permission on 'employee_records'.",
            {"resource": "employee_records", "action": action},
        )


# Record -------------------------------------------------------------------------------


@router.get("/employees")
async def list_employees(request: Request, auth: View) -> dict[str, Any]:
    """List pattern over hr.v_employee_list. Fields: office, office_tree (eq only: that
    office and all below it), designation, post, status, class, gender, blood_group,
    home_district, joining_date, date_of_birth, prl_start_date, is_sample, employee_no,
    personal_file_no, name, nid_last4. Keyword over names, employee_no, personal_file_no
    and nid_last4. Fields hidden for the user by field rules are not offered."""
    return await employees.list_employees(auth.conn, request.query_params)


@router.get("/employees/{employee_id}")
async def get_employee(employee_id: EmployeeId, auth: View) -> dict[str, Any]:
    """The full record with field_meta; hidden fields are left out."""
    return await employees.record(auth.conn, employee_id)


@router.post("/employees", status_code=201)
async def create_employee(body: EmployeeCreate, auth: Create) -> dict[str, Any]:
    """Core fields, the first name row and the permanent and mailing addresses in one
    transaction. Postings, status and class come from service events (step 34)."""
    body = await employees.fill_defaults(auth.conn, body)
    employees.check_create(await load_rules(auth.conn, employees.RESOURCE), body)
    return await employees.create(auth.conn, body)


@router.patch("/employees/{employee_id}")
async def update_employee(employee_id: EmployeeId, body: EmployeePatch, auth: Edit) -> dict[str, Any]:
    """Allow-listed core fields; a field that is 'hidden' or 'read' for you gives 403
    'field_not_editable'; a stale version gives 409."""
    return await employees.update(auth.conn, employee_id, body.version, changes_of(body))


@router.post("/employees/{employee_id}/name-changes", status_code=201)
async def change_name(employee_id: EmployeeId, body: NameChange, auth: Edit) -> list[dict[str, Any]]:
    """Closes the current name the day before effective_from and adds the new one."""
    return await employees.change_name(auth.conn, employee_id, body)


@router.post("/employees/{employee_id}/address-changes", status_code=201)
async def change_address(employee_id: EmployeeId, body: AddressChange, auth: Edit) -> list[dict[str, Any]]:
    """Closes the current address of that kind the day before effective_from and adds the new one."""
    return await employees.change_address(auth.conn, employee_id, body)


@router.get("/employees/{employee_id}/pds")
async def personal_data_sheet(
    employee_id: EmployeeId, request: Request, auth: View, response: Response
) -> dict[str, Any]:
    """Every field of the Personal Data Sheet (spec 46). Encrypted numbers are shown in full
    only when the server has the key and the user may see the NID (each reveal is logged);
    otherwise the last 4 digits."""
    key = request.app.state.settings.enc_key
    if key is not None:
        await auth.conn.execute("SELECT set_config('app.enc_key', %s, true)", (key.get_secret_value(),))
    response.headers["Cache-Control"] = NO_STORE
    return await pds.pds(auth.conn, employee_id, key is not None)


@router.get("/employees/{employee_id}/pds-details")
async def get_pds_details(employee_id: EmployeeId, auth: View) -> dict[str, Any]:
    """The Personal Data Sheet values entered on the Employee Register (spec 47); {} when none."""
    return await pds.details(auth.conn, employee_id)


@router.put("/employees/{employee_id}/pds-details")
async def put_pds_details(employee_id: EmployeeId, body: PdsDetailsIn, auth: Edit) -> dict[str, Any]:
    """Writes only the fields sent; null clears a value."""
    return await pds.save_details(auth.conn, employee_id, body.model_dump(exclude_unset=True))


@router.put("/employees/{employee_id}/cash-security")
async def set_cash_security(employee_id: EmployeeId, body: PdsSecretIn, auth: EncKeyDep) -> dict[str, Any]:
    """Stores the cash security account encrypted; the answer has the last 4 characters only."""
    await _require(auth, "edit")
    return await pds.set_cash_security(auth.conn, employee_id, body.value.get_secret_value())


@router.get("/employees/{employee_id}/names")
async def names(employee_id: EmployeeId, auth: View) -> list[dict[str, Any]]:
    return await employees.names(auth.conn, employee_id)


@router.get("/employees/{employee_id}/addresses")
async def addresses(employee_id: EmployeeId, auth: View) -> list[dict[str, Any]]:
    return await employees.addresses(auth.conn, employee_id)


# Quotas -------------------------------------------------------------------------------


@router.get("/employees/{employee_id}/quotas")
async def quotas(employee_id: EmployeeId, auth: View) -> list[dict[str, Any]]:
    return await employees.quotas(auth.conn, employee_id)


@router.post("/employees/{employee_id}/quotas", status_code=201)
async def add_quota(employee_id: EmployeeId, body: QuotaIn, auth: Edit) -> dict[str, Any]:
    return await employees.add_quota(auth.conn, employee_id, body)


@router.patch("/employee-quotas/{quota_id}")
async def update_quota(quota_id: uuid.UUID, body: QuotaPatch, auth: Edit) -> dict[str, Any]:
    return await employees.update_quota(auth.conn, quota_id, body.version, changes_of(body))


# History (read-only) --------------------------------------------------------------------


@router.get("/employees/{employee_id}/postings")
async def postings(employee_id: EmployeeId, auth: View) -> list[dict[str, Any]]:
    return await employees.postings(auth.conn, employee_id)


@router.get("/employees/{employee_id}/status-history")
async def status_history(employee_id: EmployeeId, auth: View) -> list[dict[str, Any]]:
    return await employees.status_history(auth.conn, employee_id)


@router.get("/employees/{employee_id}/class-history")
async def class_history(employee_id: EmployeeId, auth: View) -> list[dict[str, Any]]:
    return await employees.class_history(auth.conn, employee_id)


@router.get("/employees/{employee_id}/service-book")
async def service_book(employee_id: EmployeeId, auth: View) -> list[dict[str, Any]]:
    """hr.service_book in date order; disciplinary rows only where the database allows."""
    return await employees.service_book(auth.conn, employee_id)


@router.get("/employees/{employee_id}/pay-history")
async def pay_history(employee_id: EmployeeId, auth: PayView) -> list[dict[str, Any]]:
    """Needs pay_fixation 'view' (and the employee visible)."""
    return await employees.pay_history(auth.conn, employee_id)


# NID / E-TIN ----------------------------------------------------------------------------


async def _set_secret(
    auth: AuthContext, employee_id: uuid.UUID, field: str, body: SecretIn
) -> dict[str, Any]:
    await _require(auth, "edit")
    return await employees.set_secret(auth.conn, employee_id, field, body.value.get_secret_value())


@router.put("/employees/{employee_id}/nid")
async def set_nid(employee_id: EmployeeId, body: SecretIn, auth: EncKeyDep) -> dict[str, Any]:
    """Stores the NID encrypted; the answer has the last 4 characters only."""
    return await _set_secret(auth, employee_id, "nid", body)


@router.put("/employees/{employee_id}/etin")
async def set_etin(employee_id: EmployeeId, body: SecretIn, auth: EncKeyDep) -> dict[str, Any]:
    """Stores the E-TIN encrypted; the answer has the last 4 characters only."""
    return await _set_secret(auth, employee_id, "etin", body)


@router.post("/employees/{employee_id}/reveal")
async def reveal(
    employee_id: EmployeeId, body: RevealIn, auth: EncKeyDep, response: Response
) -> dict[str, Any]:
    """The full value, logged in hr.sensitive_reveals by the database; 403
    'not_permitted' when the field is hidden for you."""
    response.headers["Cache-Control"] = NO_STORE
    return await employees.reveal(auth.conn, employee_id, body.field)


# Photo / signature ----------------------------------------------------------------------


@router.put("/employees/{employee_id}/photo")
async def set_photo(employee_id: EmployeeId, body: DocumentRef, auth: Edit) -> dict[str, Any]:
    return await employees.set_image(auth.conn, employee_id, "photo", body.document_id)


@router.put("/employees/{employee_id}/signature")
async def set_signature(employee_id: EmployeeId, body: DocumentRef, auth: Edit) -> dict[str, Any]:
    return await employees.set_image(auth.conn, employee_id, "signature", body.document_id)

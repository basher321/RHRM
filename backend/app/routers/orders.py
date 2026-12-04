"""Joining and release (spec 34): /api/v1/appointments, /transfer-orders,
/promotion-orders, /charge-handovers. Resources service_events, transfers, promotions.

Records are never deleted: 'cancel' sets status 'cancelled' with a reason. Only a draft
can be edited. Issuing needs 'approve' and, in the database, a checker who is not the
maker.
"""

import uuid
from typing import Annotated, Any

from fastapi import APIRouter, Depends, Request

from app.errors import AppError
from app.schemas.common import changes_of
from app.schemas.orders import (
    AppointmentIn,
    AppointmentJoin,
    AppointmentPatch,
    HandoverIn,
    HandoverPatch,
    JoinIn,
    PromotionIn,
    PromotionPatch,
    ReasonIn,
    ReleaseIn,
    StayCancelIn,
    TransferIn,
    TransferPatch,
    VersionOnly,
)
from app.security.deps import AuthContext, require
from app.services import orders
from app.services.orders import APPOINTMENTS as AP
from app.services.orders import HANDOVERS as HO
from app.services.orders import PROMOTIONS as PR
from app.services.orders import TRANSFERS as TR

router = APIRouter(prefix="/api/v1", tags=["joining and release"])


def _dep(resource: str, action: str) -> Any:
    return Annotated[AuthContext, Depends(require(resource, action))]


SeView, SeCreate, SeEdit, SeApprove = (
    _dep("service_events", a) for a in ("view", "create", "edit", "approve")
)
TrView, TrCreate, TrEdit, TrApprove = (_dep("transfers", a) for a in ("view", "create", "edit", "approve"))
PrView, PrCreate, PrEdit, PrApprove = (_dep("promotions", a) for a in ("view", "create", "edit", "approve"))
Id = uuid.UUID


# Appointments --------------------------------------------------------------------------


@router.get("/appointments")
async def list_appointments(request: Request, auth: SeView) -> dict[str, Any]:
    """Fields status, office, designation, order_no, order_date, join_by_date,
    candidate_name; keyword over order_no and candidate names."""
    return await orders.list_rows(auth.conn, AP, request.query_params)


@router.get("/appointments/{record_id}")
async def get_appointment(record_id: Id, auth: SeView) -> dict[str, Any]:
    return await orders.record(auth.conn, AP, record_id)


@router.post("/appointments", status_code=201)
async def create_appointment(body: AppointmentIn, auth: SeCreate) -> dict[str, Any]:
    return await orders.create(auth.conn, AP, body.model_dump(mode="python"))


@router.patch("/appointments/{record_id}")
async def update_appointment(record_id: Id, body: AppointmentPatch, auth: SeEdit) -> dict[str, Any]:
    return await orders.update(auth.conn, AP, record_id, body.version, changes_of(body))


@router.post("/appointments/{record_id}/issue")
async def issue_appointment(record_id: Id, body: VersionOnly, auth: SeApprove) -> dict[str, Any]:
    return await orders.set_status(auth.conn, AP, record_id, body.version, "issued")


@router.post("/appointments/{record_id}/cancel")
async def cancel_appointment(record_id: Id, body: ReasonIn, auth: SeEdit) -> dict[str, Any]:
    return await orders.set_status(
        auth.conn, AP, record_id, body.version, "cancelled", {"cancel_reason": body.reason}
    )


@router.post("/appointments/{record_id}/lapse")
async def lapse_appointment(record_id: Id, body: VersionOnly, auth: SeEdit) -> dict[str, Any]:
    return await orders.set_status(auth.conn, AP, record_id, body.version, "lapsed")


@router.post("/appointments/{record_id}/join")
async def join_appointment(record_id: Id, body: AppointmentJoin, auth: SeEdit) -> dict[str, Any]:
    """Creates the employee and joins: first posting, 'employed' status and class."""
    given = {"designation_id": body.designation_id, "post_id": body.post_id, "class_id": body.class_id}
    service = {k: v for k, v in given.items() if v is not None}
    return await orders.join_appointment(
        auth.conn, record_id, body.version, body.joined_on, body.employee, service
    )


# Transfer orders -----------------------------------------------------------------------


@router.get("/transfer-orders")
async def list_transfers(request: Request, auth: TrView) -> dict[str, Any]:
    """Fields status, employee, from_office, to_office, order_no, order_date,
    release_date, joined_on, employee_name."""
    return await orders.list_rows(auth.conn, TR, request.query_params)


@router.get("/transfer-orders/{record_id}")
async def get_transfer(record_id: Id, auth: TrView) -> dict[str, Any]:
    return await orders.record(auth.conn, TR, record_id)


@router.post("/transfer-orders", status_code=201)
async def create_transfer(body: TransferIn, auth: TrCreate) -> dict[str, Any]:
    return await orders.create(auth.conn, TR, body.model_dump(mode="python"))


@router.patch("/transfer-orders/{record_id}")
async def update_transfer(record_id: Id, body: TransferPatch, auth: TrEdit) -> dict[str, Any]:
    return await orders.update(auth.conn, TR, record_id, body.version, changes_of(body))


@router.post("/transfer-orders/{record_id}/issue")
async def issue_transfer(record_id: Id, body: VersionOnly, auth: TrApprove) -> dict[str, Any]:
    return await orders.set_status(auth.conn, TR, record_id, body.version, "issued")


@router.post("/transfer-orders/{record_id}/release")
async def release_transfer(record_id: Id, body: ReleaseIn, auth: TrEdit) -> dict[str, Any]:
    return await orders.set_status(
        auth.conn, TR, record_id, body.version, "released", {"release_date": body.release_date}
    )


@router.post("/transfer-orders/{record_id}/join")
async def join_transfer(record_id: Id, body: JoinIn, auth: TrEdit) -> dict[str, Any]:
    return await orders.set_status(
        auth.conn, TR, record_id, body.version, "joined", {"joined_on": body.joined_on}
    )


@router.post("/transfer-orders/{record_id}/stay")
async def stay_transfer(record_id: Id, body: ReasonIn, auth: TrApprove) -> dict[str, Any]:
    """Issued orders only; the reason is kept in cancel_reason."""
    return await orders.set_status(
        auth.conn, TR, record_id, body.version, "stayed", {"cancel_reason": body.reason}
    )


@router.post("/transfer-orders/{record_id}/cancel")
async def cancel_transfer(record_id: Id, body: ReasonIn, auth: TrEdit) -> dict[str, Any]:
    return await orders.set_status(
        auth.conn, TR, record_id, body.version, "cancelled", {"cancel_reason": body.reason}
    )


@router.post("/transfer-orders/stay-cancel")
async def stay_or_cancel_transfer(body: StayCancelIn, auth: TrEdit) -> dict[str, Any]:
    """The design's Stay / Cancel Transfer Order form: the order by its number, the action,
    its date and the reason. Staying needs approve permission (the database checks too)."""
    if body.action == "stay" and not await orders.has_permission(auth.conn, "transfers", "approve"):
        raise AppError(403, "forbidden", "Staying a transfer order needs approve permission on transfers.")
    found = await orders.find_by_order_no(auth.conn, TR, body.order_no)
    return await orders.set_status(
        auth.conn,
        TR,
        found["id"],
        found["version"],
        "stayed" if body.action == "stay" else "cancelled",
        {"cancel_reason": body.reason, "action_date": body.action_date},
    )


# Promotion orders ----------------------------------------------------------------------


@router.get("/promotion-orders")
async def list_promotions(request: Request, auth: PrView) -> dict[str, Any]:
    """Fields status, employee, to_office, to_designation, order_no, order_date,
    release_date, joined_on, employee_name."""
    return await orders.list_rows(auth.conn, PR, request.query_params)


@router.get("/promotion-orders/{record_id}")
async def get_promotion(record_id: Id, auth: PrView) -> dict[str, Any]:
    return await orders.record(auth.conn, PR, record_id)


@router.post("/promotion-orders", status_code=201)
async def create_promotion(body: PromotionIn, auth: PrCreate) -> dict[str, Any]:
    return await orders.create(auth.conn, PR, body.model_dump(mode="python"))


@router.patch("/promotion-orders/{record_id}")
async def update_promotion(record_id: Id, body: PromotionPatch, auth: PrEdit) -> dict[str, Any]:
    return await orders.update(auth.conn, PR, record_id, body.version, changes_of(body))


@router.post("/promotion-orders/{record_id}/issue")
async def issue_promotion(record_id: Id, body: VersionOnly, auth: PrApprove) -> dict[str, Any]:
    return await orders.set_status(auth.conn, PR, record_id, body.version, "issued")


@router.post("/promotion-orders/{record_id}/release")
async def release_promotion(record_id: Id, body: ReleaseIn, auth: PrEdit) -> dict[str, Any]:
    return await orders.set_status(
        auth.conn, PR, record_id, body.version, "released", {"release_date": body.release_date}
    )


@router.post("/promotion-orders/{record_id}/join")
async def join_promotion(record_id: Id, body: JoinIn, auth: PrEdit) -> dict[str, Any]:
    return await orders.set_status(
        auth.conn, PR, record_id, body.version, "joined", {"joined_on": body.joined_on}
    )


@router.post("/promotion-orders/{record_id}/cancel")
async def cancel_promotion(record_id: Id, body: ReasonIn, auth: PrEdit) -> dict[str, Any]:
    return await orders.set_status(
        auth.conn, PR, record_id, body.version, "cancelled", {"cancel_reason": body.reason}
    )


# Charge handovers ----------------------------------------------------------------------


@router.get("/charge-handovers")
async def list_handovers(request: Request, auth: SeView) -> dict[str, Any]:
    """Fields status, office, handed_over_by, taken_over_by, handover_date."""
    return await orders.list_rows(auth.conn, HO, request.query_params)


@router.get("/charge-handovers/{record_id}")
async def get_handover(record_id: Id, auth: SeView) -> dict[str, Any]:
    return await orders.record(auth.conn, HO, record_id)


@router.post("/charge-handovers", status_code=201)
async def create_handover(body: HandoverIn, auth: SeCreate) -> dict[str, Any]:
    return await orders.create(auth.conn, HO, body.model_dump(mode="python"))


@router.patch("/charge-handovers/{record_id}")
async def update_handover(record_id: Id, body: HandoverPatch, auth: SeEdit) -> dict[str, Any]:
    return await orders.update(auth.conn, HO, record_id, body.version, changes_of(body))


@router.post("/charge-handovers/{record_id}/complete")
async def complete_handover(record_id: Id, body: VersionOnly, auth: SeEdit) -> dict[str, Any]:
    return await orders.set_status(auth.conn, HO, record_id, body.version, "completed")


@router.post("/charge-handovers/{record_id}/cancel")
async def cancel_handover(record_id: Id, body: ReasonIn, auth: SeEdit) -> dict[str, Any]:
    """charge_handovers has no cancel_reason column; the reason is appended to remarks."""
    return await orders.cancel_handover(auth.conn, record_id, body.version, body.reason)

"""Pay fixation (spec 39 A; resource pay_fixation): single fixations, proposals, annual
increments, batches, pay scale mappings and change, due increments, current pay."""

import uuid
from datetime import date
from typing import Annotated, Any

from fastapi import APIRouter, Query, Request

from app.listing import run_list
from app.register_routes import mount
from app.schemas.payroll import IncrementRun, ProposeInitial, ProposePromotion, ProposePunishment, ScaleChange
from app.security.deps import CurrentUserDep
from app.services import payroll as svc
from app.services import registers as eng

OnDate = Annotated[date | None, Query(alias="date")]
TAG = "pay fixation"
router = APIRouter(prefix="/api/v1", tags=[TAG])


# Fixed paths first (they would otherwise match /pay-fixations/{id}).


@router.get("/pay-fixations/due-increments")
async def due_increments(request: Request, auth: CurrentUserDep) -> dict[str, Any]:
    await eng.require(auth.conn, svc.FIXATION, "view")
    return await run_list(auth.conn, svc.DUE_INCREMENTS, request.query_params)


@router.get("/pay-fixations/promotions-without-fixation")
async def promotions_without_fixation(request: Request, auth: CurrentUserDep) -> dict[str, Any]:
    await eng.require(auth.conn, svc.FIXATION, "view")
    return await run_list(auth.conn, svc.PROMOTIONS_WITHOUT_FIXATION, request.query_params)


@router.post("/pay-fixations/propose-initial", status_code=201)
async def propose_initial(body: ProposeInitial, auth: CurrentUserDep) -> dict[str, Any]:
    return await svc.propose_initial(
        auth.conn, body.employee_id, body.grade_no, body.step_no, body.effective_from
    )


@router.post("/pay-fixations/propose-promotion", status_code=201)
async def propose_promotion(body: ProposePromotion, auth: CurrentUserDep) -> dict[str, Any]:
    return await svc.propose_promotion(auth.conn, body.promotion_order_id)


@router.post("/pay-fixations/propose-punishment", status_code=201)
async def propose_punishment(body: ProposePunishment, auth: CurrentUserDep) -> dict[str, Any]:
    return await svc.propose_punishment(auth.conn, body.punishment_id, body.grade_no, body.step_no)


@router.post("/pay-fixations/increment-run")
async def increment_run(body: IncrementRun, auth: CurrentUserDep) -> dict[str, Any]:
    """Dry run: outcome per employee and counts. Real run: the new batch id (timeout 300 s)."""
    return await svc.increment_run(auth.conn, body.increment_date, body.dry_run)


@router.post("/pay-fixations/propose-scale-change")
async def propose_scale_change(body: ScaleChange, auth: CurrentUserDep) -> dict[str, Any]:
    return await svc.propose_scale_change(auth.conn, body.to_scale_id, body.effective_from)


@router.get("/pay-fixation-batches/{batch_id}")
async def batch(batch_id: uuid.UUID, auth: CurrentUserDep) -> dict[str, Any]:
    await eng.require(auth.conn, svc.FIXATION, "view")
    return await svc.batch_with_fixations(auth.conn, batch_id)


@router.get("/employees/{employee_id}/pay-on")
async def pay_on(employee_id: uuid.UUID, auth: CurrentUserDep, on: OnDate = None) -> dict[str, Any]:
    """hr.pay_on: the issued fixation in force on ?date= (default today)."""
    return await svc.pay_on(auth.conn, employee_id, on or date.today())


mount(router, "/pay-fixations", svc.FIXATIONS, TAG, create=svc.create_fixation, update=svc.update_fixation)
mount(router, "/pay-fixation-batches", svc.BATCHES, TAG)
mount(router, "/pay-scale-mappings", svc.SCALE_MAPPINGS, TAG)

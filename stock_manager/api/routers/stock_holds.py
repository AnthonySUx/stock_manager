"""做饭时「正在用」的库存提示（#282）。"""

from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, Depends, Response
from sqlalchemy.orm import Session

from stock_manager.api import activity
from stock_manager.api import stock_hold_services as service
from stock_manager.api.db import get_session
from stock_manager.api.idempotency import WriteRoute, retryable
from stock_manager.api.members import ActivityActor
from stock_manager.api.stock_hold_schemas import StockHoldResponse, StockHoldsResponse, StockHoldUpdate

router = APIRouter(route_class=WriteRoute)
DBSession = Annotated[Session, Depends(get_session)]


@router.put("/{cook_id}", response_model=StockHoldsResponse)
@retryable
def replace_holds(cook_id: UUID, data: StockHoldUpdate, actor: ActivityActor, db: DBSession):
    """Create or replace the amounts one cook is using. It never changes stock."""
    holds = service.replace_holds(db, str(cook_id), data, activity.actor_member_id(actor.member))
    return StockHoldsResponse(
        cook_id=str(cook_id), expires_at=holds[0].expires_at if holds else None,
        lines=[StockHoldResponse.model_validate(hold) for hold in holds],
    )


@router.delete("/{cook_id}", status_code=204)
def release_holds(cook_id: UUID, actor: ActivityActor, db: DBSession) -> Response:
    """Release everything one cook is using. Safe to repeat."""
    service.release_cook(db, str(cook_id))
    return Response(status_code=204)

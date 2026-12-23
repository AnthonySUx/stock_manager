"""Meal wishes and their member votes."""

from typing import Annotated

from fastapi import APIRouter, Depends, Response
from sqlalchemy.orm import Session

from stock_manager.api import activity
from stock_manager.api import localization, wish_services as service
from stock_manager.api.calendar_services import last_cooked_dates
from stock_manager.api.db import get_session
from stock_manager.api.idempotency import WriteRoute, retryable
from stock_manager.api.meal_schemas import VoteInput
from stock_manager.api.members import ActivityActor, require_member
from stock_manager.api.models import HouseholdMember, MealWish, MealWishVote
from stock_manager.api.wish_schemas import WishCreate, WishPlan, WishResponse, WishStatus

router = APIRouter(route_class=WriteRoute)
DBSession = Annotated[Session, Depends(get_session)]
ActingMember = Annotated[HouseholdMember, Depends(require_member)]


def _responses(db: Session, wishes: list[MealWish]) -> list[WishResponse]:
    today = localization.today(db)
    cooked = last_cooked_dates(db, (wish.recipe_id for wish in wishes))
    return [
        WishResponse.model_validate(wish).model_copy(update={
            "past_target": wish.status == "open" and wish.target_date is not None and wish.target_date < today,
            "last_cooked_on": cooked.get(wish.recipe_id),
        })
        for wish in wishes
    ]


def _response(db: Session, wish_id: int) -> WishResponse:
    return _responses(db, [service.get_wish(db, wish_id)])[0]


@router.get("", response_model=list[WishResponse])
def list_wishes(db: DBSession, status: WishStatus = "open"):
    return _responses(db, service.list_wishes(db, status))


@router.post("", response_model=WishResponse, status_code=201)
@retryable
@activity.audited()
def create_wish(actor: ActivityActor, data: WishCreate, db: DBSession, member: ActingMember):
    wish = service.create_wish(db, data, member.id)
    wish_id = wish.id
    db.commit()
    return _response(db, wish_id)


@router.post("/{wish_id}/plan", response_model=WishResponse)
@retryable
@activity.audited()
def plan_wish(
    wish_id: int, data: WishPlan, db: DBSession,
    actor: ActivityActor,
):
    wish = service.get_wish(db, wish_id, for_update=True)
    service.plan_wish(db, wish, data, activity.actor_member_id(actor.member))
    db.commit()
    return _response(db, wish_id)


@router.post("/{wish_id}/dismiss", response_model=WishResponse)
@activity.audited()
def dismiss_wish(actor: ActivityActor, wish_id: int, db: DBSession):
    wish = service.get_wish(db, wish_id, for_update=True)
    service.require_open(wish)
    wish.status = "dismissed"
    db.commit()
    return _response(db, wish_id)


@router.put("/{wish_id}/vote", response_model=WishResponse)
@activity.audited()
def put_vote(actor: ActivityActor, wish_id: int, data: VoteInput, db: DBSession, member: ActingMember):
    service.require_open(service.get_wish(db, wish_id, for_update=True))
    service.change_vote(db, MealWishVote, {"wish_id": wish_id}, member.id, data.value)
    db.commit()
    return _response(db, wish_id)


@router.delete("/{wish_id}/vote", status_code=204)
@activity.audited()
def delete_vote(actor: ActivityActor, wish_id: int, db: DBSession, member: ActingMember) -> Response:
    service.require_open(service.get_wish(db, wish_id, for_update=True))
    service.change_vote(db, MealWishVote, {"wish_id": wish_id}, member.id, None)
    db.commit()
    return Response(status_code=204)

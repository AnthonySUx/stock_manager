"""Meal wishes and their member votes."""

from datetime import date
from typing import Annotated

from fastapi import APIRouter, Depends, Response
from sqlalchemy.orm import Session

from stock_manager.api import localization, wish_services as service
from stock_manager.api.db import get_session
from stock_manager.api.meal_schemas import VoteInput
from stock_manager.api.members import optional_member, require_member
from stock_manager.api.models import HouseholdMember, MealWish, MealWishVote
from stock_manager.api.wish_schemas import WishCreate, WishPlan, WishResponse, WishStatus

router = APIRouter()
DBSession = Annotated[Session, Depends(get_session)]
ActingMember = Annotated[HouseholdMember, Depends(require_member)]


def _response(wish: MealWish, today: date) -> WishResponse:
    past_target = wish.status == "open" and wish.target_date is not None and wish.target_date < today
    return WishResponse.model_validate(wish).model_copy(update={"past_target": past_target})


@router.get("", response_model=list[WishResponse])
def list_wishes(db: DBSession, status: WishStatus = "open"):
    today = localization.today(db)
    return [_response(wish, today) for wish in service.list_wishes(db, status)]


@router.post("", response_model=WishResponse, status_code=201)
def create_wish(data: WishCreate, db: DBSession, member: ActingMember):
    wish = service.create_wish(db, data, member.id)
    wish_id = wish.id
    db.commit()
    return _response(service.get_wish(db, wish_id), localization.today(db))


@router.post("/{wish_id}/plan", response_model=WishResponse)
def plan_wish(
    wish_id: int, data: WishPlan, db: DBSession,
    member: Annotated[HouseholdMember | None, Depends(optional_member)],
):
    wish = service.get_wish(db, wish_id, for_update=True)
    service.plan_wish(db, wish, data, member.id if member else None)
    db.commit()
    return _response(service.get_wish(db, wish_id), localization.today(db))


@router.post("/{wish_id}/dismiss", response_model=WishResponse)
def dismiss_wish(wish_id: int, db: DBSession):
    wish = service.get_wish(db, wish_id, for_update=True)
    service.require_open(wish)
    wish.status = "dismissed"
    db.commit()
    return _response(service.get_wish(db, wish_id), localization.today(db))


@router.put("/{wish_id}/vote", response_model=WishResponse)
def put_vote(wish_id: int, data: VoteInput, db: DBSession, member: ActingMember):
    service.require_open(service.get_wish(db, wish_id, for_update=True))
    service.change_vote(db, MealWishVote, {"wish_id": wish_id}, member.id, data.value)
    db.commit()
    return _response(service.get_wish(db, wish_id), localization.today(db))


@router.delete("/{wish_id}/vote", status_code=204)
def delete_vote(wish_id: int, db: DBSession, member: ActingMember) -> Response:
    service.require_open(service.get_wish(db, wish_id, for_update=True))
    service.change_vote(db, MealWishVote, {"wish_id": wish_id}, member.id, None)
    db.commit()
    return Response(status_code=204)

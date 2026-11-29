"""Household meal plans and their entries."""

from datetime import date
from typing import Annotated

from fastapi import APIRouter, Depends, Query, Response
from sqlalchemy.orm import Session

from stock_manager.api import meal_services as service
from stock_manager.api.db import get_session
from stock_manager.api.meal_schemas import (
    MealCreate,
    MealEntryInput,
    MealEntryOrder,
    MealEntryResponse,
    MealResponse,
    MealStatusUpdate,
    MealUpdate,
    VoteInput,
)
from stock_manager.api.members import optional_member, require_member
from stock_manager.api.models import HouseholdMember, MealEntryVote
from stock_manager.api.schemas import DateStr
from stock_manager.api.wish_services import change_vote

router = APIRouter()
DBSession = Annotated[Session, Depends(get_session)]
ActingMember = Annotated[HouseholdMember, Depends(require_member)]


@router.get("", response_model=list[MealResponse])
def list_meals(
    db: DBSession,
    start: Annotated[DateStr | None, Query(alias="from")] = None,
    end: Annotated[DateStr | None, Query(alias="to")] = None,
):
    return service.list_meals(
        db, date.fromisoformat(start) if start else None, date.fromisoformat(end) if end else None,
    )


@router.get("/{meal_id}", response_model=MealResponse)
def get_meal(meal_id: int, db: DBSession):
    return service.get_meal(db, meal_id)


@router.post("", response_model=MealResponse, status_code=201)
def create_meal(
    data: MealCreate, db: DBSession,
    member: Annotated[HouseholdMember | None, Depends(optional_member)],
):
    meal = service.create_meal(db, data, member.id if member else None)
    meal_id = meal.id
    db.commit()
    return service.get_meal(db, meal_id)


@router.patch("/{meal_id}", response_model=MealResponse)
def update_meal(meal_id: int, data: MealUpdate, db: DBSession):
    meal = service.get_meal(db, meal_id, for_update=True)
    changes = data.model_dump(exclude_unset=True)
    if "date" in changes:
        changes["date"] = date.fromisoformat(changes["date"])
    for name, value in changes.items():
        setattr(meal, name, value)
    db.commit()
    return service.get_meal(db, meal_id)


@router.delete("/{meal_id}", status_code=204)
def delete_meal(meal_id: int, db: DBSession) -> Response:
    db.delete(service.get_meal(db, meal_id, for_update=True))
    db.commit()
    return Response(status_code=204)


@router.post("/{meal_id}/entries", response_model=MealResponse, status_code=201)
def add_entry(meal_id: int, data: MealEntryInput, db: DBSession):
    meal = service.get_meal(db, meal_id, for_update=True)
    service.append_entry(db, meal, data)
    db.commit()
    return service.get_meal(db, meal_id)


@router.delete("/{meal_id}/entries/{entry_id}", status_code=204)
def delete_entry(meal_id: int, entry_id: int, db: DBSession) -> Response:
    meal = service.get_meal(db, meal_id, for_update=True)
    db.delete(service.get_meal_entry(db, meal, entry_id))
    db.commit()
    return Response(status_code=204)


@router.put("/{meal_id}/entries/order", response_model=MealResponse)
def order_entries(meal_id: int, data: MealEntryOrder, db: DBSession):
    meal = service.get_meal(db, meal_id, for_update=True)
    service.reorder_entries(db, meal, data.entry_ids)
    db.commit()
    return service.get_meal(db, meal_id)


@router.post("/{meal_id}/status", response_model=MealResponse)
def set_status(meal_id: int, data: MealStatusUpdate, db: DBSession):
    meal = service.get_meal(db, meal_id, for_update=True)
    meal.status = data.status
    db.commit()
    return service.get_meal(db, meal_id)



def _set_entry_vote(db: Session, meal_id: int, entry_id: int, member_id: int, vote: VoteInput | None):
    meal = service.get_meal(db, meal_id, for_update=True)
    service.get_meal_entry(db, meal, entry_id)
    service.require_planned(meal)
    change_vote(db, MealEntryVote, {"entry_id": entry_id}, member_id, vote.value if vote else None)
    db.commit()
    return meal


@router.put("/{meal_id}/entries/{entry_id}/vote", response_model=MealEntryResponse)
def put_entry_vote(meal_id: int, entry_id: int, data: VoteInput, db: DBSession, member: ActingMember):
    meal = _set_entry_vote(db, meal_id, entry_id, member.id, data)
    return service.get_meal_entry(db, meal, entry_id, for_update=False)


@router.delete("/{meal_id}/entries/{entry_id}/vote", status_code=204)
def delete_entry_vote(meal_id: int, entry_id: int, db: DBSession, member: ActingMember) -> Response:
    _set_entry_vote(db, meal_id, entry_id, member.id, None)
    return Response(status_code=204)

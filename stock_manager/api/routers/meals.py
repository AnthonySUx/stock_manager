"""Household meal plans and their entries."""

from collections import Counter
from datetime import date
from typing import Annotated

from fastapi import APIRouter, Depends, Query, Response
from sqlalchemy import select, update
from sqlalchemy.orm import Session

from stock_manager.api import activity
from stock_manager.api import meal_services as service
from stock_manager.api.calendar_services import last_cooked_dates
from stock_manager.api.cross_space import CrossSpaceAuth
from stock_manager.api.db import get_session
from stock_manager.api.idempotency import WriteRoute, retryable
from stock_manager.api.space_scope import current_space, use_space
from stock_manager.api.meal_schemas import (
    MealCopy,
    MealCreate,
    MealEntryInput,
    MealEntryOrder,
    MealEntryResponse,
    MealResponse,
    MealStatusUpdate,
    MealUpdate,
    VoteInput,
)
from stock_manager.api.members import ActivityActor, require_member
from stock_manager.api.models import HouseholdMember, Meal, MealEntry, MealEntryVote, MealWish, RecipeUsageHistory, utcnow
from stock_manager.api.schemas import DateStr
from stock_manager.api.wish_services import change_vote

router = APIRouter(route_class=WriteRoute)
DBSession = Annotated[Session, Depends(get_session)]
ActingMember = Annotated[HouseholdMember, Depends(require_member)]


def _cooked_in_meals(db: Session, meal_ids: list[int]) -> Counter[tuple[int, int]]:
    """How many times each (meal, recipe) was cooked with that meal_id."""
    if not meal_ids:
        return Counter()
    rows = db.execute(
        select(RecipeUsageHistory.meal_id, RecipeUsageHistory.recipe_id).where(
            RecipeUsageHistory.meal_id.in_(meal_ids),
            RecipeUsageHistory.event_type == "cooked",
        )
    ).all()
    return Counter((meal_id, recipe_id) for meal_id, recipe_id in rows)


def _mark_cooked(responses: list[MealResponse], cooked_in_meal: Counter[tuple[int, int]]) -> None:
    for response in responses:
        left = Counter({recipe: n for (meal, recipe), n in cooked_in_meal.items() if meal == response.id})
        # A recipe listed twice in one meal: the first entries in order take the cooks.
        for entry in sorted(response.entries, key=lambda e: e.position):
            if entry.recipe_id is not None and left[entry.recipe_id] > 0:
                entry.cooked = True
                left[entry.recipe_id] -= 1


def _meal_responses(db: Session, meals: list[Meal]) -> list[MealResponse]:
    cooked = last_cooked_dates(db, (entry.recipe_id for meal in meals for entry in meal.entries))
    responses = [MealResponse.model_validate(meal) for meal in meals]
    for response in responses:
        for entry in response.entries:
            entry.last_cooked_on = cooked.get(entry.recipe_id)
    _mark_cooked(responses, _cooked_in_meals(db, [meal.id for meal in meals]))
    return responses


def _meal_response(db: Session, meal_id: int) -> MealResponse:
    return _meal_responses(db, [service.get_meal(db, meal_id)])[0]


@router.get("", response_model=list[MealResponse])
def list_meals(
    db: DBSession,
    start: Annotated[DateStr | None, Query(alias="from")] = None,
    end: Annotated[DateStr | None, Query(alias="to")] = None,
):
    meals = service.list_meals(
        db, date.fromisoformat(start) if start else None, date.fromisoformat(end) if end else None,
    )
    return _meal_responses(db, meals)


@router.get("/{meal_id}", response_model=MealResponse)
def get_meal(meal_id: int, db: DBSession):
    return _meal_response(db, meal_id)


@router.post("", response_model=MealResponse, status_code=201)
@retryable
@activity.audited()
def create_meal(
    data: MealCreate, db: DBSession,
    actor: ActivityActor,
):
    meal = service.create_meal(db, data, activity.actor_member_id(actor.member))
    meal_id = meal.id
    db.commit()
    return _meal_response(db, meal_id)


@router.post("/{meal_id}/copy", response_model=MealResponse, status_code=201)
@retryable
def copy_meal(meal_id: int, data: MealCopy, db: DBSession, auth: CrossSpaceAuth, actor: ActivityActor):
    copied_id = service.copy_meal(db, meal_id, data, auth, actor.operation_id)
    with use_space(db, data.target_space_id):
        return _meal_response(db, copied_id)


@router.patch("/{meal_id}", response_model=MealResponse)
@activity.audited()
def update_meal(actor: ActivityActor, meal_id: int, data: MealUpdate, db: DBSession):
    meal = service.get_meal(db, meal_id, for_update=True)
    changes = data.model_dump(exclude_unset=True)
    if "date" in changes:
        changes["date"] = date.fromisoformat(changes["date"])
    for name, value in changes.items():
        setattr(meal, name, value)
    db.commit()
    return _meal_response(db, meal_id)


@router.delete("/{meal_id}", status_code=204)
@activity.audited()
def delete_meal(actor: ActivityActor, meal_id: int, db: DBSession) -> Response:
    meal = service.get_meal(db, meal_id, for_update=True)
    entries = select(MealEntry).where(MealEntry.meal_id == meal_id)
    entry_ids = select(MealEntry.id).where(MealEntry.meal_id == meal_id)
    activity.note_deleted(db, db.scalars(select(MealEntryVote).where(MealEntryVote.entry_id.in_(entry_ids))))
    activity.note_deleted(db, db.scalars(entries))
    for model in (MealWish, RecipeUsageHistory):
        match = (model.space_id == current_space(db), model.meal_id == meal_id)
        activity.note_bulk_change(db, db.scalars(select(model).where(*match)), {"meal_id": None})
        db.execute(update(model).where(*match).values(meal_id=None))
    meal.deleted_at = utcnow()
    meal.deleted_by_member_id = activity.actor_member_id(actor.member)
    db.commit()
    return Response(status_code=204)


@router.post("/{meal_id}/entries", response_model=MealResponse, status_code=201)
@retryable
@activity.audited()
def add_entry(actor: ActivityActor, meal_id: int, data: MealEntryInput, db: DBSession):
    meal = service.get_meal(db, meal_id, for_update=True)
    service.append_entry(db, meal, data)
    db.commit()
    return _meal_response(db, meal_id)


@router.delete("/{meal_id}/entries/{entry_id}", status_code=204)
@activity.audited()
def delete_entry(actor: ActivityActor, meal_id: int, entry_id: int, db: DBSession) -> Response:
    meal = service.get_meal(db, meal_id, for_update=True)
    entry = service.get_meal_entry(db, meal, entry_id)
    activity.note_deleted(db, entry.votes)
    db.delete(entry)
    db.commit()
    return Response(status_code=204)


@router.put("/{meal_id}/entries/order", response_model=MealResponse)
@activity.audited()
def order_entries(actor: ActivityActor, meal_id: int, data: MealEntryOrder, db: DBSession):
    meal = service.get_meal(db, meal_id, for_update=True)
    service.reorder_entries(db, meal, data.entry_ids)
    db.commit()
    return _meal_response(db, meal_id)


@router.post("/{meal_id}/status", response_model=MealResponse)
@activity.audited()
def set_status(actor: ActivityActor, meal_id: int, data: MealStatusUpdate, db: DBSession):
    meal = service.get_meal(db, meal_id, for_update=True)
    meal.status = data.status
    db.commit()
    return _meal_response(db, meal_id)



def _set_entry_vote(db: Session, meal_id: int, entry_id: int, member_id: int, vote: VoteInput | None):
    meal = service.get_meal(db, meal_id, for_update=True)
    service.get_meal_entry(db, meal, entry_id)
    service.require_planned(meal)
    change_vote(db, MealEntryVote, {"entry_id": entry_id}, member_id, vote.value if vote else None)
    db.commit()
    return meal


@router.put("/{meal_id}/entries/{entry_id}/vote", response_model=MealEntryResponse)
@activity.audited()
def put_entry_vote(actor: ActivityActor, meal_id: int, entry_id: int, data: VoteInput, db: DBSession, member: ActingMember):
    meal = _set_entry_vote(db, meal_id, entry_id, member.id, data)
    entry = service.get_meal_entry(db, meal, entry_id, for_update=False)
    response = MealEntryResponse.model_validate(entry)
    response.last_cooked_on = last_cooked_dates(db, [entry.recipe_id]).get(entry.recipe_id)
    whole = _meal_response(db, meal_id)
    response.cooked = next((e.cooked for e in whole.entries if e.id == entry_id), False)
    return response


@router.delete("/{meal_id}/entries/{entry_id}/vote", status_code=204)
@activity.audited()
def delete_entry_vote(actor: ActivityActor, meal_id: int, entry_id: int, db: DBSession, member: ActingMember) -> Response:
    _set_entry_vote(db, meal_id, entry_id, member.id, None)
    return Response(status_code=204)

"""Create and plan wishes, and read their votes."""

from datetime import date

from sqlalchemy import select
from sqlalchemy.orm import Session, joinedload, selectinload

from stock_manager.api import meal_services
from stock_manager.api.errors import APIError
from stock_manager.api.meal_schemas import MealCreate, MealEntryInput, VoteValue
from stock_manager.api.space_scope import missing_id_status
from stock_manager.api.models import MealEntryVote, MealWish, MealWishVote, Recipe, utcnow
from stock_manager.api.wish_schemas import WishCreate, WishPlan, WishStatus


def _wish_details():
    return (
        joinedload(MealWish.recipe),
        selectinload(MealWish.votes).joinedload(MealWishVote.member),
    )


def list_wishes(db: Session, status: WishStatus) -> list[MealWish]:
    return list(db.scalars(
        select(MealWish).options(*_wish_details()).where(MealWish.status == status)
        .order_by(MealWish.created_at, MealWish.id),
    ))


def get_wish(db: Session, wish_id: int, *, for_update: bool = False) -> MealWish:
    wish = None
    if 0 < wish_id <= 2**63 - 1:
        statement = select(MealWish).where(MealWish.id == wish_id)
        if for_update:
            statement = statement.with_for_update()
        else:
            statement = statement.options(*_wish_details())
        wish = db.scalar(statement)
    if wish is None:
        raise APIError(404, "wish_not_found", "Wish not found")
    return wish


def require_open(wish: MealWish) -> None:
    if wish.status != "open":
        raise APIError(409, "wish_not_open", "Wish is not open")


def create_wish(db: Session, data: WishCreate, proposer_id: int) -> MealWish:
    recipe_id = data.recipe_id
    if recipe_id is not None and (
        not 0 < recipe_id <= 2**63 - 1 or db.scalar(
            select(Recipe.id).where(Recipe.id == recipe_id).with_for_update(),
        ) is None
    ):
        raise APIError(missing_id_status(db), "wish_entry_invalid", "Recipe for wish not found", recipe_id=recipe_id)

    wish = MealWish(
        recipe_id=recipe_id, text=data.text, target_slot=data.target_slot,
        target_date=date.fromisoformat(data.target_date) if data.target_date else None,
        proposed_by_member_id=proposer_id,
    )
    db.add(wish)
    db.flush()
    return wish


def plan_wish(db: Session, wish: MealWish, data: WishPlan, creator_id: int | None) -> None:
    require_open(wish)
    entry_data = MealEntryInput(recipe_id=wish.recipe_id, text=wish.text)
    if data.meal_id is None:
        meal = meal_services.create_meal(
            db, MealCreate(date=data.date, slot=data.slot, entries=[entry_data]), creator_id,
        )
        entry = meal.entries[0]
    else:
        meal = meal_services.get_meal(db, data.meal_id, for_update=True)
        if meal.status == "done":
            meal.status = "planned"
        meal_services.require_planned(meal)
        entry = meal_services.append_entry(db, meal, entry_data)

    source_votes = db.scalars(select(MealWishVote).where(
        MealWishVote.wish_id == wish.id,
    ).with_for_update())
    db.add_all([
        MealEntryVote(entry_id=entry.id, member_id=vote.member_id,
                      value=vote.value, updated_at=vote.updated_at)
        for vote in source_votes
    ])
    wish.meal_id = meal.id
    wish.status = "planned"


def change_vote(
    db: Session,
    vote_model: type[MealEntryVote] | type[MealWishVote],
    target: dict[str, int],
    member_id: int,
    value: VoteValue | None,
) -> None:
    """Set or clear one vote while its enclosing meal or wish is locked."""
    key = {**target, "member_id": member_id}
    existing = db.scalar(select(vote_model).filter_by(**key).with_for_update())
    if value is None:
        if existing is not None:
            db.delete(existing)
    elif existing is None:
        db.add(vote_model(**key, value=value))
    else:
        existing.value = value
        existing.updated_at = utcnow()

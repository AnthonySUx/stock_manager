"""Meal planning, meal entry ordering, and cook completion."""

from collections import Counter
from datetime import date, timedelta

from sqlalchemy import case, or_, select, update
from sqlalchemy.orm import Session, joinedload, selectinload

from stock_manager.api import activity
from stock_manager.api.auth import AuthContext
from stock_manager.api.cross_space import target_space
from stock_manager.api.errors import APIError
from stock_manager.api.localization import today
from stock_manager.api.meal_schemas import MEAL_SLOTS, MealCopy, MealCreate, MealEntryInput
from stock_manager.api.space_scope import current_space, missing_id_status, use_space
from stock_manager.api.models import Meal, MealEntry, MealEntryVote, MealWish, Recipe, RecipeUsageHistory, utcnow

_MAX_DATE_SPAN = 61


def _entry_details():
    return (
        joinedload(MealEntry.recipe),
        selectinload(MealEntry.votes).joinedload(MealEntryVote.member),
    )


def _with_entries():
    return selectinload(Meal.entries).options(*_entry_details())


def list_meals(db: Session, start: date | None, end: date | None) -> list[Meal]:
    if start is None and end is None:
        current = today(db)
        dates = or_(Meal.date.between(current, current + timedelta(days=7)),
                    (Meal.date < current) & (Meal.status == "planned"))
    else:
        # A single bound defines a window of up to 62 inclusive dates.
        if start is None:
            start = date.fromordinal(max(date.min.toordinal(), end.toordinal() - _MAX_DATE_SPAN))
        if end is None:
            end = date.fromordinal(min(date.max.toordinal(), start.toordinal() + _MAX_DATE_SPAN))
        if not 0 <= (end - start).days <= _MAX_DATE_SPAN:
            raise APIError(422, "meal_date_range_invalid", "Meal date range must cover 1–62 days")
        dates = Meal.date.between(start, end)

    slot_order = case({slot: order for order, slot in enumerate(MEAL_SLOTS)}, value=Meal.slot)
    statement = select(Meal).options(_with_entries()).where(dates).order_by(
        Meal.date, slot_order, Meal.id,
    )
    return list(db.scalars(statement))


def get_meal(db: Session, meal_id: int, *, for_update: bool = False) -> Meal:
    meal = None
    if 0 < meal_id <= 2**63 - 1:
        statement = select(Meal).where(Meal.id == meal_id)
        if for_update:
            if db.get_bind().dialect.name == "sqlite":
                # SQLite 忽略 FOR UPDATE，先取得写锁，再读取仍存在的这顿饭。
                db.execute(
                    update(Meal).where(
                        Meal.id == meal_id, Meal.space_id == current_space(db), Meal.deleted_at.is_(None),
                    ).values(updated_at=Meal.updated_at).execution_options(synchronize_session=False),
                )
            statement = statement.with_for_update().execution_options(populate_existing=True)
        else:
            statement = statement.options(_with_entries())
        meal = db.scalar(statement)
    if meal is None:
        raise APIError(404, "meal_not_found", "Meal not found")
    return meal


def soft_delete_meal(db: Session, meal: Meal, member_id: int | None) -> None:
    entries = select(MealEntry).where(MealEntry.meal_id == meal.id)
    entry_ids = select(MealEntry.id).where(MealEntry.meal_id == meal.id)
    activity.note_deleted(db, db.scalars(select(MealEntryVote).where(MealEntryVote.entry_id.in_(entry_ids))))
    activity.note_deleted(db, db.scalars(entries))
    for model in (MealWish, RecipeUsageHistory):
        match = (model.space_id == current_space(db), model.meal_id == meal.id)
        activity.note_bulk_change(db, db.scalars(select(model).where(*match)), {"meal_id": None})
        db.execute(update(model).where(*match).values(meal_id=None))
    meal.deleted_at = utcnow()
    meal.deleted_by_member_id = member_id


def meal_has_entries(db: Session, meal_id: int) -> bool:
    # 锁定读读取最新已提交的菜，避免 MySQL 在可重复读下使用旧快照。
    return db.scalar(
        select(MealEntry.id).where(MealEntry.meal_id == meal_id).limit(1).with_for_update(),
    ) is not None


def require_planned(meal: Meal) -> None:
    if meal.status != "planned":
        raise APIError(409, "meal_not_planned", "Meal is not planned")


def get_meal_entry(
    db: Session, meal: Meal, entry_id: int, *, for_update: bool = True,
) -> MealEntry:
    entry = None
    if 0 < entry_id <= 2**63 - 1:
        statement = select(MealEntry).where(MealEntry.meal_id == meal.id, MealEntry.id == entry_id)
        if for_update:
            statement = statement.with_for_update()
        else:
            statement = statement.options(*_entry_details())
        entry = db.scalar(statement)
    if entry is None:
        raise APIError(404, "meal_entry_not_found", "Meal entry not found")
    return entry


def _check_recipes(db: Session, entries: list[MealEntryInput]) -> None:
    ids = {entry.recipe_id for entry in entries if entry.recipe_id is not None}
    if not ids:
        return
    found = set(db.scalars(select(Recipe.id).where(Recipe.id.in_(
        recipe_id for recipe_id in ids if 0 < recipe_id <= 2**63 - 1
    )).order_by(Recipe.id).with_for_update()))
    for entry in entries:
        if entry.recipe_id is not None and entry.recipe_id not in found:
            raise APIError(
                missing_id_status(db), "meal_entry_invalid", "Recipe for meal entry not found",
                recipe_id=entry.recipe_id,
            )


def create_meal(db: Session, data: MealCreate, creator_id: int | None) -> Meal:
    _check_recipes(db, data.entries)
    meal = Meal(
        date=date.fromisoformat(data.date), slot=data.slot, note=data.note, status=data.status,
        created_by_member_id=creator_id,
        entries=[MealEntry(position=position, **entry.model_dump())
                 for position, entry in enumerate(data.entries)],
    )
    db.add(meal)
    db.flush()
    return meal


def copy_meal(db: Session, meal_id: int, data: MealCopy, auth: AuthContext, operation_id: str) -> int:
    source_id = current_space(db)
    with target_space(db, auth, data.target_space_id) as member:
        with use_space(db, source_id):
            original = get_meal(db, meal_id)
            entries = [
                MealEntry(position=entry.position, recipe_id=entry.recipe_id)
                if entry.recipe is not None and entry.recipe.space_id is None
                else MealEntry(position=entry.position, text=entry.title[:100])
                for entry in original.entries
            ]
            meal = Meal(date=original.date, slot=original.slot, note=original.note, status=data.status,
                        created_by_member_id=member.id, entries=entries)
        db.add(meal)
        db.flush()
        copied_id = meal.id
        activity.record(db, member=member, action="meal.copy", entity_type="meal", entity_id=copied_id,
                        changes={}, operation_id=operation_id)
    db.commit()
    return copied_id


def append_entry(db: Session, meal: Meal, data: MealEntryInput) -> MealEntry:
    _check_recipes(db, [data])
    entries = list(db.scalars(select(MealEntry).where(MealEntry.meal_id == meal.id).with_for_update()))
    position = max((entry.position for entry in entries), default=-1) + 1
    entry = MealEntry(meal_id=meal.id, position=position, **data.model_dump())
    db.add(entry)
    db.flush()
    return entry


def reorder_entries(db: Session, meal: Meal, entry_ids: list[int]) -> None:
    entries = {entry.id: entry for entry in db.scalars(
        select(MealEntry).where(MealEntry.meal_id == meal.id).with_for_update(),
    )}
    if db.info.get("session_account_id") is not None and set(entry_ids) - entries.keys():
        raise APIError(404, "meal_entry_not_found", "Meal entry not found")
    if len(entry_ids) != len(entries) or set(entry_ids) != entries.keys():
        raise APIError(422, "meal_entry_order_invalid", "Supply each of the meal's entry IDs once")
    for position, entry_id in enumerate(entry_ids):
        entries[entry_id].position = position


def _meal_recipe_counts(db: Session, meal_id: int) -> Counter[int]:
    return Counter(db.scalars(select(MealEntry.recipe_id).where(
        MealEntry.meal_id == meal_id, MealEntry.recipe_id.is_not(None),
    ).with_for_update()))


def meal_for_cook(db: Session, meal_id: int, recipe_id: int) -> tuple[Meal, Counter[int]]:
    meal = get_meal(db, meal_id, for_update=True)
    require_planned(meal)
    needed = _meal_recipe_counts(db, meal_id)
    if recipe_id not in needed:
        raise APIError(422, "meal_recipe_mismatch", "Recipe is not part of the meal")
    return meal, needed


def finish_meal_if_cooked(db: Session, meal: Meal, needed: Counter[int]) -> None:
    cooked = Counter(db.scalars(select(RecipeUsageHistory.recipe_id).where(
        RecipeUsageHistory.meal_id == meal.id,
        RecipeUsageHistory.event_type == "cooked",
    ).with_for_update()))
    if needed and needed <= cooked:
        meal.status = "done"

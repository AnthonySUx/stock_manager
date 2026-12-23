"""Apply the current space to ORM reads and writes."""

from contextlib import contextmanager
from functools import lru_cache

from sqlalchemy import event, inspect, or_, select
from sqlalchemy.orm import Session, with_loader_criteria

from stock_manager.api.errors import APIError
from stock_manager.api.models import (
    ActivityLog, AIJob, Category, DiningNote, DiningNotePhoto, HouseholdEquipment, HouseholdMember, Item, Meal,
    MealEntry, MealEntryVote, MealWish, MealWishVote, ProductNotePhoto, ReceiptAliasName, ReceiptItemAlias, Recipe,
    RecipeCoverChoice, RecipeEquipment, RecipeFavorite, RecipeIngredient, RecipePhoto, RecipePhotoHidden, RecipeStep,
    RecipeUsageHistory, RestockItem, Setting, Space, StockHold, Trashable, WriteReceipt,
)

LOCAL_MODELS = (
    ActivityLog, AIJob, Category, DiningNote, HouseholdEquipment, HouseholdMember, Item, Meal, MealWish,
    ProductNotePhoto, ReceiptItemAlias, RecipeCoverChoice, RecipeFavorite, RecipePhotoHidden, RecipeUsageHistory,
    RestockItem, Setting, StockHold, WriteReceipt,
)
GLOBAL_MODELS = (Recipe, RecipePhoto)
CHILDREN = (
    (DiningNotePhoto, "note_id", DiningNote),
    (MealEntry, "meal_id", Meal),
    (MealWishVote, "wish_id", MealWish),
    (ReceiptAliasName, "alias_id", ReceiptItemAlias),
    (RecipeEquipment, "recipe_id", Recipe),
    (RecipeIngredient, "recipe_id", Recipe),
    (RecipeStep, "recipe_id", Recipe),
)


def enforce_sqlite_foreign_keys(connection, _record) -> None:
    cursor = connection.cursor()
    try:
        cursor.execute("PRAGMA foreign_keys = ON")
    finally:
        cursor.close()


def current_space(db: Session) -> int:
    return db.info["space_id"]


@contextmanager
def use_space(db: Session, space_id: int):
    previous = db.info.get("space_id")
    db.info["space_id"] = space_id
    try:
        yield
    finally:
        if previous is None:
            db.info.pop("space_id", None)
        else:
            db.info["space_id"] = previous


@contextmanager
def bypass(db: Session):
    previous = db.info.get("space_bypass")
    db.info["space_bypass"] = True
    try:
        yield
    finally:
        if previous is None:
            db.info.pop("space_bypass", None)
        else:
            db.info["space_bypass"] = previous


def legacy_id(db: Session) -> int:
    return db.scalar(select(Space.id).where(Space.legacy.is_(True)))


def _visible_parent(parent, space_id, include_deleted):
    table = parent.__table__
    condition = table.c.space_id == space_id
    if parent in GLOBAL_MODELS:
        condition = or_(condition, table.c.space_id.is_(None))
    if not include_deleted and issubclass(parent, Trashable):
        condition = condition & table.c.deleted_at.is_(None)
    return condition


def _scope_criteria(space_id, include_deleted):
    for model in LOCAL_MODELS + GLOBAL_MODELS:
        condition = model.space_id == space_id
        if model in GLOBAL_MODELS:
            condition = or_(condition, model.space_id.is_(None))
        if not include_deleted and issubclass(model, Trashable):
            condition = condition & model.deleted_at.is_(None)
        yield with_loader_criteria(model, condition, include_aliases=True, propagate_to_loaders=False)

    related = CHILDREN
    if not include_deleted:
        related += (
            (RecipePhoto, "recipe_id", Recipe),
            (RecipeCoverChoice, "recipe_id", Recipe),
            (RecipeFavorite, "recipe_id", Recipe),
            (RecipeUsageHistory, "recipe_id", Recipe),
        )
    for child, attribute, parent in related:
        parent_table = parent.__table__
        parents = select(parent_table.c.id).where(_visible_parent(parent, space_id, include_deleted))
        yield with_loader_criteria(
            child, getattr(child, attribute).in_(parents), include_aliases=True, propagate_to_loaders=False,
        )

    entry, meal = MealEntry.__table__, Meal.__table__
    yield with_loader_criteria(
        MealEntryVote, MealEntryVote.entry_id.in_(select(entry.c.id).join(
            meal, meal.c.id == entry.c.meal_id,
        ).where(_visible_parent(Meal, space_id, include_deleted))), include_aliases=True, propagate_to_loaders=False,
    )


@lru_cache(maxsize=128)
def _criteria_for_space(space_id: int, include_deleted: bool):
    return tuple(_scope_criteria(space_id, include_deleted))


def missing_id_status(db: Session, legacy_status: int = 422) -> int:
    return 404 if db.info.get("session_account_id") is not None else legacy_status


def require_visible_ids(db: Session, model, identifiers, *, code: str, detail: str) -> None:
    ids = {identifier for identifier in identifiers if identifier is not None}
    if not ids or db.info.get("session_account_id") is None:
        return
    visible = set(db.scalars(select(model.id).where(
        model.id.in_(identifier for identifier in ids if 0 < identifier <= 2**63 - 1),
    )))
    if ids != visible:
        raise APIError(404, code, detail)


@event.listens_for(Session, "do_orm_execute")
def _scope_reads(execute):
    db = execute.session
    if (not execute.is_select or not execute.is_orm_statement or db.info.get("space_bypass")
            or execute.execution_options.get("space_bypass")):
        return
    space_id = db.info.get("space_id")
    if space_id is not None:
        # Every SELECT is covered, including loads launched from newly created objects.
        execute.statement = execute.statement.options(*_criteria_for_space(
            space_id, execute.execution_options.get("include_deleted", False),
        ))


@event.listens_for(Session, "before_flush")
def _scope_writes(db, flush_context, instances):
    unscoped = db.info.get("space_bypass")
    space_id = db.info.get("space_id")
    for row in db.new:
        if not isinstance(row, LOCAL_MODELS + GLOBAL_MODELS):
            continue
        if unscoped and not (isinstance(row, RecipePhoto) and row.space_id is None):
            continue
        if isinstance(row, ActivityLog) and row.entity_type == "account":
            continue
        if isinstance(row, Recipe) and (row.source_type or "howtocook") == "howtocook":
            if row.space_id is not None:
                raise ValueError("Built-in recipes must be global")
            continue
        if isinstance(row, RecipePhoto) and row.origin == "howtocook" and row.space_id is None:
            parent = db.execute(select(Recipe.space_id).where(Recipe.id == row.recipe_id)).one_or_none()
            if parent is not None and parent.space_id is None:
                continue
        if space_id is None:
            if row.space_id is None:
                raise ValueError("A space must be specified when creating space data")
        elif row.space_id is None:
            row.space_id = space_id
        elif row.space_id != space_id:
            raise ValueError("Cannot create data in a different space")

    if space_id is not None and not unscoped:
        for row in db.dirty | db.deleted:
            if isinstance(row, LOCAL_MODELS + GLOBAL_MODELS):
                state = inspect(row)
                if row.space_id != space_id or state.attrs.space_id.history.has_changes():
                    raise ValueError("Cannot change data outside the current space")

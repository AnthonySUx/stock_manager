"""Recover deleted records in the current space and purge expired records."""

from datetime import datetime
from typing import Literal

from pydantic import BaseModel
from sqlalchemy import delete, select
from sqlalchemy.orm import Session

from stock_manager.api import activity
from stock_manager.api.category_services import get_category, get_default_uncategorized
from stock_manager.api.errors import APIError
from stock_manager.api.models import (
    DiningNote, DiningNotePhoto, HouseholdMember, Item, Meal, Recipe, RecipeFavorite,
    RecipeUsageHistory, RestockItem,
)
from stock_manager.api.photo_services import delete_recipe_photos
from stock_manager.api.services import calculate_item_status
from stock_manager.api.space_scope import current_space

TrashType = Literal["item", "restock", "recipe", "meal", "dining_note"]
_MODELS = {
    "item": Item, "restock": RestockItem, "recipe": Recipe, "meal": Meal, "dining_note": DiningNote,
}


class TrashEntry(BaseModel):
    type: TrashType
    id: int
    title: str
    deleted_at: datetime
    deleted_by_member_id: int | None
    deleted_by_member_name: str | None


def list_deleted(db: Session) -> list[TrashEntry]:
    entries = []
    for kind, model in _MODELS.items():
        if kind in ("item", "restock"):
            title_fields = (model.name,)
        elif kind == "meal":
            title_fields = (Meal.date, Meal.slot, Meal.note)
        else:
            title_fields = (model.title,)
        rows = db.execute(
            select(model.id, model.deleted_at, model.deleted_by_member_id, HouseholdMember.name, *title_fields)
            .outerjoin(HouseholdMember, HouseholdMember.id == model.deleted_by_member_id)
            .where(model.space_id == current_space(db), model.deleted_at.is_not(None))
            .execution_options(include_deleted=True),
        )
        for identifier, deleted_at, member_id, member_name, *details in rows:
            if kind == "meal":
                day, slot, note = details
                title = note or f"{day.isoformat()} {slot}"
            else:
                title, = details
            entries.append(TrashEntry(
                type=kind, id=identifier, title=title, deleted_at=deleted_at,
                deleted_by_member_id=member_id, deleted_by_member_name=member_name,
            ))
    return sorted(entries, key=lambda entry: (entry.deleted_at, entry.id, entry.type), reverse=True)


def _lock_sqlite_transaction(db: Session) -> None:
    """Serialize restore with purge on SQLite, where FOR UPDATE is unavailable."""
    if db.get_bind().dialect.name == "sqlite":
        connection = db.connection()
        if not connection.connection.driver_connection.in_transaction:
            connection.exec_driver_sql("BEGIN IMMEDIATE")


@activity.audited()
def restore(db: Session, kind: str, identifier: int, *, member=None, operation_id=None) -> None:
    model = _MODELS.get(kind)
    if model is None:
        raise APIError(422, "trash_type_invalid", "Unknown trash type")
    record = None
    if 0 < identifier <= 2**63 - 1:
        _lock_sqlite_transaction(db)
        record = db.scalar(select(model).where(
            model.id == identifier, model.space_id == current_space(db), model.deleted_at.is_not(None),
        ).execution_options(include_deleted=True).with_for_update())
    if record is None:
        raise APIError(404, "trash_not_found", "Deleted record not found")

    if isinstance(record, (Item, RestockItem)):
        category_id = record.category_id
        if (category_id is not None or isinstance(record, Item)) and (
            category_id is None or get_category(db, category_id) is None
        ):
            record.category_id = get_default_uncategorized(db).id
    if isinstance(record, Item):
        if record.owner_member_id is not None:
            owner = db.scalar(select(HouseholdMember.id).where(
                HouseholdMember.id == record.owner_member_id, HouseholdMember.archived_at.is_(None),
            ))
            if owner is None:
                record.owner_member_id = None
        if record.status != "moved":
            record.status = calculate_item_status(record.quantity_value, record.current_expiration_date, db)
    record.deleted_by_member_id = None
    record.deleted_at = None
    db.commit()


def purge_deleted(db: Session, before: datetime) -> set[str]:
    """Permanently remove expired rows in the runner's unscoped transaction."""
    _lock_sqlite_transaction(db)
    hashes = set()
    # Restock rows can refer to stock. Cascades handle meal, dining, and
    # recipe children except the legacy recipe photo/history/favorite FKs.
    for model in (DiningNote, Meal, Recipe, RestockItem, Item):
        while ids := list(db.scalars(
            select(model.id).where(model.deleted_at < before)
            .order_by(model.deleted_at, model.id).limit(500).with_for_update(),
        )):
            if model is Recipe:
                hashes.update(delete_recipe_photos(db, ids))
                for child in (RecipeFavorite, RecipeUsageHistory):
                    db.execute(delete(child).where(child.recipe_id.in_(ids)))
            elif model is DiningNote:
                hashes.update(db.scalars(select(DiningNotePhoto.sha256).where(DiningNotePhoto.note_id.in_(ids))))
            db.execute(delete(model).where(model.id.in_(ids), model.deleted_at < before))
    return hashes

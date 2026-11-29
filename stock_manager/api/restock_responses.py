"""Batch-load derived information for shopping list responses."""

from collections import defaultdict

from sqlalchemy import select
from sqlalchemy.orm import Session

from stock_manager.api import localization
from stock_manager.api.models import Item, RestockItem
from stock_manager.api.note_photos import restock_note_photo_counts
from stock_manager.api.recipe_services import _name_keys
from stock_manager.api.schemas import RestockItemResponse


def _stocked_today_by_name(db: Session) -> dict[str, set[int]]:
    start, end = localization.household_day_utc_bounds(db, localization.today(db))
    by_name = defaultdict(set)
    for item_id, name in db.execute(select(Item.id, Item.name).where(
        Item.created_at >= start, Item.created_at < end,
    )):
        for key in _name_keys(name):
            by_name[key].add(item_id)
    return by_name


def restock_responses(db: Session, items: list[RestockItem]) -> list[RestockItemResponse]:
    by_name = _stocked_today_by_name(db) if any(item.status == "pending" for item in items) else {}
    photo_counts = restock_note_photo_counts(db, items)
    responses = []
    for item in items:
        response = RestockItemResponse.model_validate(item)
        response.note_photo_count = photo_counts.get(item.id, 0)
        if item.status == "pending":
            matches = {item_id for key in _name_keys(item.name) for item_id in by_name.get(key, ())}
            response.stocked_today_item_ids = sorted(matches)
        responses.append(response)
    return responses


def restock_response(db: Session, item: RestockItem) -> RestockItemResponse:
    return restock_responses(db, [item])[0]

"""Read-only suggestions for reviewing a restock purchase."""

from datetime import date, timedelta

from sqlalchemy import select
from sqlalchemy.orm import Session, joinedload

from stock_manager.api.localization import today
from stock_manager.api.models import Item, RestockItem
from stock_manager.api.recipe_services import _normalize_name
from stock_manager.api.schemas import StockDraftResponse


def _unopened_expiration(item: Item, current: date) -> str | None:
    if item.unopened_expiration_date == "infinite":
        return "infinite"
    try:
        purchased = date.fromisoformat(item.purchase_date)
        expires = date.fromisoformat(item.unopened_expiration_date)
        shelf_life = expires - purchased
        if shelf_life < timedelta(0):
            return None
        return (current + shelf_life).isoformat()
    except (ValueError, OverflowError):
        return None


def _owner(item: Item) -> tuple[str | None, int | None]:
    member = item.owner_member
    if member is not None and not member.archived:
        return member.name, member.id
    return item.owner.strip() or None, None


def build_stock_draft(db: Session, restock: RestockItem) -> StockDraftResponse:
    current = today(db)
    source = restock.source_item
    if source is not None and source.status == "moved":
        source = None
    normalized_name = _normalize_name(restock.name).lower()
    items = select(Item.id, Item.name).order_by(
        Item.created_at.desc(), Item.id.desc(),
    ).execution_options(yield_per=500)
    if source is not None:
        items = items.where(Item.id != source.id)
    candidates = db.execute(items.where(Item.status != "moved"))
    try:
        match = next((item_id for item_id, name in candidates
                      if _normalize_name(name).lower() == normalized_name), None)
    finally:
        candidates.close()
    last_same_name = db.scalar(select(Item).options(joinedload(Item.owner_member)).where(Item.id == match)) if match is not None else None

    values = dict.fromkeys(StockDraftResponse.model_fields.keys() - {"basis"})
    basis = dict.fromkeys(values, "none")
    values["purchase_date"] = current.isoformat()
    basis["purchase_date"] = "today"
    if restock.quantity_value is not None:
        values["purchased_quantity"] = restock.quantity_value
        basis["purchased_quantity"] = "restock_item"
    if restock.category_id is not None:
        values["category_id"] = restock.category_id
        basis["category_id"] = "restock_item"
    elif source is not None:
        values["category_id"] = source.category_id
        basis["category_id"] = "source_item"

    for item, origin in ((source, "source_item"), (last_same_name, "last_same_name")):
        if item is None:
            continue
        if values["owner"] is None:
            owner, member_id = _owner(item)
            if owner is not None:
                values.update(owner=owner, owner_member_id=member_id)
                basis.update(owner=origin, owner_member_id=origin)
        if values["location"] is None and item.location.strip():
            values["location"] = item.location
            basis["location"] = origin
        if values["unopened_expiration_date"] is None:
            expiration = _unopened_expiration(item, current)
            if expiration is not None:
                values["unopened_expiration_date"] = expiration
                basis["unopened_expiration_date"] = origin

    return StockDraftResponse(**values, basis=basis)

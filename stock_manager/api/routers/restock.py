"""Restock items REST API router."""

from typing import Optional

from fastapi import APIRouter, Depends, Query
from sqlalchemy.orm import Session

from stock_manager.api import activity, media, schemas
from stock_manager.api.members import ActivityActor
from stock_manager.api.idempotency import WriteRoute, retryable
from stock_manager.api.db import get_session
from stock_manager.api.errors import APIError
from stock_manager.api.item_owners import OWNER_FIELDS, resolve_item_owner
from stock_manager.api.models import Item
from stock_manager.api.restock_draft import build_stock_draft
from stock_manager.api.restock_responses import restock_response, restock_responses
from stock_manager.api.space_scope import missing_id_status
from stock_manager.api.services import (
    RestockAlreadyDoneError,
    check_restock_expectations,
    complete_restock_purchase,
    create_restock_item,
    delete_restock_item,
    delete_restock_items_by_status,
    find_restock_duplicates,
    get_item,
    get_restock_item,
    get_restock_items,
    lock_restock_item,
    prepare_item_data,
    set_restock_shopping_checked,
    update_restock_item,
)

router = APIRouter(route_class=WriteRoute)

RESTOCK_ALREADY_DONE_DETAIL = "Restock item is already done"


def _validate_references(
    db: Session,
    category_id: Optional[int] = None,
    source_item_id: Optional[int] = None,
) -> Item | None:
    """Return 400 for a category or source item that does not exist (issue #43)."""
    from stock_manager.api.category_services import validate_category_exists
    if category_id is not None:
        try:
            validate_category_exists(db, category_id)
        except ValueError as e:
            raise APIError(400, "invalid_category", str(e))
    source = get_item(db, source_item_id) if source_item_id is not None else None
    if source_item_id is not None and source is None:
        raise APIError(
            missing_id_status(db, 400), "source_item_not_found", f"Source item id={source_item_id} not found"
        )
    return source


@router.get("", response_model=list[schemas.RestockItemResponse])
def list_restock(
    status: Optional[str] = Query(None),
    shopping_checked: Optional[bool] = Query(None),
    needed_now: bool | None = Query(None),
    limit: Optional[int] = Query(None, ge=1, le=100),
    offset: int = Query(0, ge=0),
    db: Session = Depends(get_session),
):
    """List restock items, optionally filtered by status and shopping check state."""
    items = get_restock_items(
        db, status=status, shopping_checked=shopping_checked, needed_now=needed_now,
        limit=limit, offset=offset, load_source_names=media.available(),
    )
    return restock_responses(db, items)


@router.get("/duplicates", response_model=schemas.RestockDuplicatesResponse)
def restock_duplicates(
    name: str = Query(..., min_length=1, max_length=255, pattern=r"\S"),
    db: Session = Depends(get_session),
):
    """Find pending restock items that look like the same thing as `name`.

    Read-only. Done items are ignored, so buying something again is never blocked.
    """
    result = find_restock_duplicates(db, name)
    entries = result["candidates"]
    responses = restock_responses(db, [entry["item"] for entry in entries])
    return {
        **result,
        "candidates": [
            {**response.model_dump(), "match_reason": entry["match_reason"]}
            for response, entry in zip(responses, entries)
        ],
    }


@router.get("/{item_id}", response_model=schemas.RestockItemResponse)
def get_restock_endpoint(
    item_id: int,
    db: Session = Depends(get_session),
):
    """Get a single restock item by ID."""
    item = get_restock_item(db, item_id)
    if item is None:
        raise APIError(404, "restock_not_found", "Restock item not found")
    return restock_response(db, item)


@router.post("", response_model=schemas.RestockItemResponse, status_code=201)
@retryable
def add_restock(
    payload: schemas.RestockItemCreate,
    actor: ActivityActor,
    db: Session = Depends(get_session),
):
    """Add a new item to the restock list."""
    source = _validate_references(db, payload.category_id, payload.source_item_id)
    item_data = payload.model_dump()
    if source is not None and "label" not in payload.model_fields_set:
        item_data["label"] = source.label
    item_data["status"] = "pending"
    return restock_response(db, create_restock_item(db, item_data, member=actor.member, operation_id=actor.operation_id))


@router.patch("/{item_id}", response_model=schemas.RestockItemResponse)
@retryable
def edit_restock(
    item_id: int,
    payload: schemas.RestockItemUpdate,
    actor: ActivityActor,
    db: Session = Depends(get_session),
):
    """Update one or more fields of a restock item."""
    item_data = payload.model_dump(exclude_unset=True)
    if "quantity_value" not in item_data and "quantity_unit" not in item_data:
        item_data.pop("expected_quantity_value", None)

    if not item_data.keys() - {"expected_quantity_value", "expected_quantity_unit"}:
        raise APIError(400, "no_fields_to_update", "No fields to update")

    _validate_references(db, item_data.get("category_id"))
    return _update_restock(db, item_id, item_data, actor)


def _update_restock(db: Session, item_id: int, item_data: dict, actor: activity.Actor):
    try:
        result = update_restock_item(db, item_id, item_data, member=actor.member, operation_id=actor.operation_id)
    except RestockAlreadyDoneError:
        raise APIError(409, "restock_already_done", RESTOCK_ALREADY_DONE_DETAIL)
    if result is None:
        raise APIError(404, "restock_not_found", "Restock item not found")
    return restock_response(db, result)


@router.post("/{item_id}/needed-now", response_model=schemas.RestockItemResponse)
def mark_needed_now(item_id: int, actor: ActivityActor, db: Session = Depends(get_session)):
    return _update_restock(db, item_id, {"needed_now": True}, actor)


@router.post("/{item_id}/not-needed-now", response_model=schemas.RestockItemResponse)
def clear_needed_now(item_id: int, actor: ActivityActor, db: Session = Depends(get_session)):
    return _update_restock(db, item_id, {"needed_now": False}, actor)


def _pending_restock(db: Session, item_id: int, *, for_update: bool = False):
    item = lock_restock_item(db, item_id) if for_update else get_restock_item(db, item_id)
    if item is None:
        raise APIError(404, "restock_not_found", "Restock item not found")
    if item.status == "done":
        raise APIError(409, "restock_already_done", RESTOCK_ALREADY_DONE_DETAIL)
    return item


@router.get("/{item_id}/stock-draft", response_model=schemas.StockDraftResponse)
def stock_draft(item_id: int, db: Session = Depends(get_session)):
    """Suggest stock fields for the purchase review without saving."""
    return build_stock_draft(db, _pending_restock(db, item_id))


@router.post("/{item_id}/done", response_model=schemas.RestockDoneResponse)
@retryable
def done_restock(
    item_id: int,
    payload: schemas.RestockDoneRequest,
    actor: ActivityActor,
    db: Session = Depends(get_session),
):
    """Stock the reviewed quantity and keep or drop any shortfall."""
    item = _pending_restock(db, item_id, for_update=True)
    check_restock_expectations(item, {
        field: getattr(payload, field)
        for field in payload.model_fields_set & {"expected_quantity_value", "expected_quantity_unit"}
    })
    purchased_qty = payload.purchased_quantity
    remaining = max((item.quantity_value or purchased_qty) - purchased_qty, 0)
    if remaining and payload.remaining_action is None:
        raise APIError(
            422, "restock_remaining_action_required", "Choose how to handle the remaining quantity",
            restock_quantity=float(item.quantity_value), purchased_quantity=float(purchased_qty),
        )
    drop_remaining = payload.remaining_action == "drop"

    # Add the purchased item(s) to stock
    final_category_id = payload.category_id or item.category_id
    if final_category_id is None:
        raise APIError(400, "category_required", "Category is required when restocking into inventory")
    from stock_manager.api.category_services import validate_category_exists
    try:
        validate_category_exists(db, final_category_id)
    except ValueError as e:
        raise APIError(400, "invalid_category", str(e))

    source = get_item(db, item.source_item_id) if item.source_item_id is not None else None
    owner_fields = payload.model_dump(include=OWNER_FIELDS, exclude_unset=True)
    if owner_fields == {"owner": None}:
        owner_fields = {}
    stock_owner = resolve_item_owner(db, owner_fields, source=source)
    location = (payload.location or "").strip() or (getattr(source, "location", "") or "").strip()
    if not location:
        raise APIError(422, "restock_item_invalid", "Invalid restock item", field="location")

    stock_data = prepare_item_data(db, {
        "name": item.name,
        "label": item.label,
        "category_id": final_category_id,
        **stock_owner,
        "location": location,
        "purchase_date": payload.purchase_date,
        "quantity_value": purchased_qty,
        "quantity_unit": item.quantity_unit or "pcs",
        "unopened_expiration_date": payload.unopened_expiration_date or "infinite",
        "opened_expiration_date": payload.opened_expiration_date,
        "opened_date": payload.opened_date,
        "notes": item.notes,
    })
    unit = item.quantity_unit or "pcs"

    try:
        stock = complete_restock_purchase(
            db, item, purchased_qty, stock_data, drop_remaining=drop_remaining,
            member=actor.member, operation_id=actor.operation_id,
        )
    except RestockAlreadyDoneError:
        raise APIError(409, "restock_already_done", RESTOCK_ALREADY_DONE_DETAIL)

    remaining_quantity = float(remaining) if not drop_remaining else 0.0
    return schemas.RestockDoneResponse(
        message=f"Added {float(purchased_qty)} {unit} to stock",
        status="pending" if remaining_quantity else "done",
        remaining_quantity=remaining_quantity,
        stock_item_id=stock.id,
    )


def _set_shopping_checked(db: Session, item_id: int, checked: bool, actor: activity.Actor):
    try:
        item = set_restock_shopping_checked(db, item_id, checked, member=actor.member, operation_id=actor.operation_id)
    except RestockAlreadyDoneError:
        raise APIError(409, "restock_already_done", RESTOCK_ALREADY_DONE_DETAIL)
    if item is None:
        raise APIError(404, "restock_not_found", "Restock item not found")
    return restock_response(db, item)


@router.post("/{item_id}/shopping-check", response_model=schemas.RestockItemResponse)
def shopping_check(item_id: int, actor: ActivityActor, db: Session = Depends(get_session)):
    """Mark a pending item as in the cart. It stays pending and nothing is stocked."""
    return _set_shopping_checked(db, item_id, True, actor)


@router.post("/{item_id}/shopping-uncheck", response_model=schemas.RestockItemResponse)
def shopping_uncheck(item_id: int, actor: ActivityActor, db: Session = Depends(get_session)):
    """Put a checked pending item back on the shopping list."""
    return _set_shopping_checked(db, item_id, False, actor)


@router.delete("/{item_id}", response_model=schemas.MessageResponse)
def delete_restock_endpoint(
    item_id: int,
    actor: ActivityActor,
    db: Session = Depends(get_session),
):
    """Delete a restock item."""
    if not delete_restock_item(db, item_id, member=actor.member, operation_id=actor.operation_id):
        raise APIError(404, "restock_not_found", "Restock item not found")
    return {"message": "Restock item deleted"}


@router.post("/clean", response_model=schemas.MessageResponse)
def clean_restock(
    actor: ActivityActor,
    status: str = Query(default="done"),
    db: Session = Depends(get_session),
):
    """Batch delete restock items by status (default: done).

    Only `done` items can be cleaned; pending items must be deleted one by one.
    """
    if status != "done":
        raise APIError(
            400, "invalid_restock_clean_status",
            f"Cannot clean restock items with status '{status}'. Allowed: ['done']",
        )
    count = delete_restock_items_by_status(db, status, member=actor.member, operation_id=actor.operation_id)
    return {"message": f"{count} restock item(s) deleted"}

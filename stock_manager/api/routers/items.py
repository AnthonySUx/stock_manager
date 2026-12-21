"""Stock items REST API router."""

from typing import Optional

from fastapi import APIRouter, Depends, Query
from sqlalchemy.orm import Session

from stock_manager.api import schemas
from stock_manager.api.models import Item
from stock_manager.api.cross_space import CrossSpaceAuth
from stock_manager.api.space_scope import use_space
from stock_manager.api.members import ActivityActor
from stock_manager.api.idempotency import WriteRoute, retryable
from stock_manager.api.db import get_session
from stock_manager.api.errors import APIError
from stock_manager.api.item_owners import OWNER_FIELDS, resolve_item_owner
from stock_manager.api.restock_responses import restock_response
from stock_manager.api.services import (
    DEPLETED_ITEM_STATUSES,
    calculate_item_status,
    consume_item,
    create_item,
    delete_item,
    delete_items_by_statuses,
    derive_item_dates_and_status,
    get_item,
    get_items,
    get_reminder_items,
    move_item,
    prepare_item_data,
    search_items as search_items_service,
    update_item,
    check_expected_quantity,
    check_expected_quantity_unit,
    lock_quantity_row,
)

router = APIRouter(route_class=WriteRoute)

# Statuses that POST /clean may delete in bulk (issue #40).
CLEANABLE_ITEM_STATUSES = {*DEPLETED_ITEM_STATUSES, "expired"}


@router.get("", response_model=list[schemas.ItemResponse])
def list_items(
    category: Optional[int] = Query(None),
    owner: Optional[str] = Query(None),
    owner_member_id: int | None = Query(None, gt=0, le=2**63 - 1),
    location: Optional[str] = Query(None),
    status: Optional[str] = Query(None),
    in_stock: bool = Query(False),
    limit: Optional[int] = Query(None, ge=1, le=100),
    offset: int = Query(0, ge=0),
    db: Session = Depends(get_session),
):
    """List stock items with optional filters."""
    return get_items(
        db,
        category=category,
        owner=owner,
        owner_member_id=owner_member_id,
        location=location,
        status=status,
        in_stock=in_stock,
        limit=limit,
        offset=offset,
    )


@router.get("/search", response_model=list[schemas.ItemResponse])
def search_items(
    keyword: str = Query(..., min_length=1),
    category: Optional[int] = Query(None),
    owner: Optional[str] = Query(None),
    owner_member_id: int | None = Query(None, gt=0, le=2**63 - 1),
    location: Optional[str] = Query(None),
    status: Optional[str] = Query(None),
    db: Session = Depends(get_session),
):
    """Search stock items by keyword and optional filters."""
    return search_items_service(
        db,
        keyword,
        category=category,
        owner=owner,
        owner_member_id=owner_member_id,
        location=location,
        status=status,
    )


@router.get("/reminders", response_model=list[schemas.ItemResponse])
def reminders(
    db: Session = Depends(get_session),
):
    """Return items that are expiring soon (first) or expired, each by id."""
    return get_reminder_items(db)


@router.get("/{item_id}", response_model=schemas.ItemResponse)
def get_item_endpoint(
    item_id: int,
    db: Session = Depends(get_session),
):
    """Get a single stock item by ID."""
    item = get_item(db, item_id)
    if item is None:
        raise APIError(404, "item_not_found", "Item not found")
    result = schemas.ItemResponse.model_validate(item)
    if item.status != "moved":
        result.status = calculate_item_status(item.quantity_value, item.current_expiration_date, db)
    return result


@router.post("", response_model=schemas.ItemResponse, status_code=201)
@retryable
def create_item_endpoint(
    payload: schemas.ItemCreate,
    actor: ActivityActor,
    db: Session = Depends(get_session),
):
    """Create a new stock item."""
    from stock_manager.api.category_services import validate_category_exists
    try:
        validate_category_exists(db, payload.category_id)
    except ValueError as e:
        raise APIError(400, "invalid_category", str(e))

    owner_fields = payload.model_dump(include=OWNER_FIELDS, exclude_unset=True)
    item_data = payload.model_dump(exclude=OWNER_FIELDS)
    item_data.update(resolve_item_owner(db, owner_fields))
    item_data = prepare_item_data(db, item_data)
    return create_item(db, item_data, member=actor.member, operation_id=actor.operation_id)


@router.patch("/{item_id}", response_model=schemas.ItemResponse)
@retryable
def update_item_endpoint(
    item_id: int,
    payload: schemas.ItemUpdate,
    actor: ActivityActor,
    db: Session = Depends(get_session),
):
    """Update one or more fields of a stock item."""
    item_data = payload.model_dump(exclude_unset=True, exclude={"expected_quantity_value", "expected_quantity_unit"})
    check_quantity = "quantity_value" in item_data and "expected_quantity_value" in payload.model_fields_set
    check_unit = bool({"quantity_value", "quantity_unit"} & item_data.keys()) and (
        "expected_quantity_unit" in payload.model_fields_set
    )

    if not item_data:
        raise APIError(400, "no_fields_to_update", "No fields to update")

    from stock_manager.api.category_services import validate_category_exists
    if "category_id" in item_data:
        try:
            validate_category_exists(db, item_data["category_id"])
        except ValueError as e:
            raise APIError(400, "invalid_category", str(e))

    if check_quantity or check_unit:
        lock_quantity_row(db, Item, item_id)
    existing = get_item(db, item_id, for_update=True)
    if existing is None:
        raise APIError(404, "item_not_found", "Item not found")

    owner_fields = item_data.keys() & OWNER_FIELDS
    item_data.update(resolve_item_owner(
        db, {field: item_data.pop(field) for field in owner_fields}, existing=existing,
    ))

    if "opened_date" in item_data and item_data["opened_date"] is None:
        item_data["opened_expiration_date"] = None

    fields = (
        "purchase_date", "unopened_expiration_date", "opened_date",
        "opened_expiration_date", "quantity_value",
    )
    merged = {field: item_data.get(field, getattr(existing, field)) for field in fields}
    item_data.update(derive_item_dates_and_status(
        merged, db,
        validate_purchase_date=bool({"purchase_date", "unopened_expiration_date"} & item_data.keys()),
    ))

    if existing.status == "moved":
        if "quantity_value" in item_data or check_unit:
            raise APIError(409, "item_not_movable", "Stock has already moved")
        item_data["status"] = "moved"

    if check_quantity:
        check_expected_quantity(existing, payload.expected_quantity_value)
    if check_unit:
        check_expected_quantity_unit(existing, payload.expected_quantity_unit)
    result = update_item(db, item_id, item_data, member=actor.member, operation_id=actor.operation_id)
    if result is None:
        raise APIError(404, "item_not_found", "Item not found")
    return result


@router.post("/{item_id}/move", response_model=schemas.ItemResponse, status_code=201)
@retryable
def move_item_endpoint(
    item_id: int, data: schemas.MoveRequest, auth: CrossSpaceAuth, actor: ActivityActor,
    db: Session = Depends(get_session),
):
    moved_id = move_item(db, item_id, data, auth, actor.operation_id)
    with use_space(db, data.target_space_id):
        return schemas.ItemResponse.model_validate(get_item(db, moved_id))


@router.post("/{item_id}/consume", response_model=schemas.ConsumeResponse)
@retryable
def consume_item_endpoint(
    item_id: int,
    payload: schemas.ConsumeRequest,
    actor: ActivityActor,
    db: Session = Depends(get_session),
):
    """Consume a portion of a stock item."""
    result = consume_item(
        db,
        item_id,
        quantity=payload.quantity,
        expected_quantity_value=payload.expected_quantity_value,
        expected_quantity_unit=payload.expected_quantity_unit,
        add_to_restock=payload.add_to_restock, member=actor.member, operation_id=actor.operation_id,
    )
    if result is None:
        raise APIError(404, "item_not_found", "Item not found")
    data = schemas.ItemResponse.model_validate(result["item"]).model_dump()
    restock = result["restock_item"]
    return schemas.ConsumeResponse(**data, restock_item=restock_response(db, restock) if restock else None)


@router.delete("/{item_id}", response_model=schemas.MessageResponse)
def delete_item_endpoint(
    item_id: int,
    actor: ActivityActor,
    add_to_restock: bool = Query(False),
    db: Session = Depends(get_session),
):
    """Delete a stock item and optionally queue its remaining amount for restock."""
    if not delete_item(db, item_id, add_to_restock=add_to_restock, member=actor.member, operation_id=actor.operation_id):
        raise APIError(404, "item_not_found", "Item not found")
    return {"message": "Item deleted"}


@router.post("/clean", response_model=schemas.MessageResponse)
def clean_items(
    actor: ActivityActor,
    statuses: list[str] = Query(default=["consumed"]),
    db: Session = Depends(get_session),
):
    """Batch delete items by statuses (default: consumed).

    Only finished items can be cleaned: `consumed`, `moved` and `expired`. Active and
    expiring-soon stock must be deleted one by one.
    """
    disallowed = sorted(set(statuses) - CLEANABLE_ITEM_STATUSES)
    if disallowed:
        raise APIError(
            400, "invalid_item_clean_status",
            f"Cannot clean items with status {disallowed}. Allowed: {sorted(CLEANABLE_ITEM_STATUSES)}",
        )
    count = delete_items_by_statuses(db, statuses, member=actor.member, operation_id=actor.operation_id)
    return {"message": f"{count} item(s) deleted"}

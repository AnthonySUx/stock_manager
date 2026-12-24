"""Business logic layer for the Stock Manager API."""

from datetime import date, timedelta
from decimal import Decimal
from typing import Optional

from sqlalchemy import case, cast, func, select
from sqlalchemy.dialects.mysql import BINARY
from sqlalchemy.orm import Query, Session, contains_eager, joinedload, selectinload

from stock_manager.api import activity
from stock_manager.api.auth import AuthContext
from stock_manager.api.category_services import (
    RECIPE_USAGE_NEVER, get_category, get_category_by_slug, get_default_uncategorized,
)
from stock_manager.api.cross_space import target_space
from stock_manager.api.equipment import catalog_order, validate_equipment_codes
from stock_manager.api.equipment_services import EQUIPMENT_CONFIGURED_KEY
from stock_manager.api.errors import APIError
from stock_manager.api.localization import today as household_today
from stock_manager.api.space_scope import current_space, use_space
from stock_manager.api.models import (
    Category, HouseholdEquipment, HouseholdMember, Item, RestockItem, Setting, utcnow,
)
from stock_manager.api.quantity import quantize_stock_quantity
from stock_manager.api.schemas import MoveRequest


# ─── Status Calculation ──────────────────────────────────────────


DEPLETED_ITEM_STATUSES = ("consumed", "moved")
PREFERENCE_FIELDS = ("daily_usage", "low_stock_days", "restock_quantity", "plan_priority")


def _calculate_status(
    quantity_value: Decimal | float,
    current_expiration_date: str,
    warning_days: int,
    today: date,
) -> str:
    """Calculate the current stock status from quantity and expiration date."""
    if quantity_value <= 0:
        return "consumed"

    if current_expiration_date == "infinite":
        return "active"

    try:
        expiration_date = date.fromisoformat(current_expiration_date)
    except ValueError:
        return "active"

    if expiration_date < today:
        return "expired"

    if expiration_date <= today + timedelta(days=warning_days):
        return "expiring soon"

    return "active"


def _get_expiration_warning_days(db: Session) -> int:
    """Return the configured global expiration warning window in days."""
    row = db.query(Setting).filter(Setting.key == "expiration_reminder_days").first()
    if row is None:
        return 2
    try:
        return max(int(row.value), 0)
    except (ValueError, TypeError):
        return 2


def refresh_item_statuses(db: Session, *, commit: bool = True) -> int:
    """Refresh stale statuses in bulk and return the number of changed rows."""
    today = household_today(db)
    warning_days = _get_expiration_warning_days(db)
    first_day = today.isoformat()
    last_day = (today + timedelta(days=warning_days)).isoformat()
    expiration = Item.current_expiration_date
    has_expiration = expiration != "infinite"
    in_stock = Item.quantity_value > 0
    conditions = (
        ("consumed", Item.quantity_value <= 0),
        ("expired", in_stock & has_expiration & (expiration < first_day)),
        ("expiring soon", in_stock & has_expiration & expiration.between(first_day, last_day)),
        ("active", in_stock & ((expiration > last_day) | ~has_expiration)),
    )

    changed = 0
    for status, condition in conditions:
        changed += db.query(Item).filter(
            Item.space_id == current_space(db), Item.deleted_at.is_(None),
            condition, Item.status != status, Item.status != "moved",
        ).update(
            {Item.status: status}, synchronize_session=False,
        )

    if changed and commit:
        db.commit()
    return changed


def ensure_fresh_statuses(db: Session) -> None:
    """Refresh stored statuses before querying by status."""
    refresh_item_statuses(db)


def calculate_item_status(
    quantity_value: Decimal | float,
    current_expiration_date: str,
    db: Session,
) -> str:
    """Calculate a single item's status using current global settings."""
    warning_days = _get_expiration_warning_days(db)
    return _calculate_status(
        quantity_value,
        current_expiration_date,
        warning_days,
        household_today(db),
    )


# ─── Stock Items ─────────────────────────────────────────────────


def _filter_item_owners(
    query: Query[Item], owner: str | None, owner_member_id: int | None,
) -> Query[Item]:
    if owner_member_id is not None:
        query = query.filter(Item.owner_member_id == owner_member_id)
    if owner is not None:
        text_owner = owner.lower()
        query = query.filter(
            Item.owner_member_id.is_(None),
            func.lower(Item.owner) == ("" if text_owner == "none" else text_owner),
        )
    return query


def get_items(
    db: Session,
    *,
    category: Optional[int] = None,
    owner: Optional[str] = None,
    owner_member_id: int | None = None,
    location: Optional[str] = None,
    status: Optional[str] = None,
    in_stock: bool = False,
    limit: Optional[int] = None,
    offset: int = 0,
) -> list[Item]:
    """Return stock items that match the optional filters."""
    ensure_fresh_statuses(db)

    query = db.query(Item).options(
        selectinload(Item.category), selectinload(Item.owner_member), selectinload(Item.holds),
    )
    if category is not None:
        query = query.filter(Item.category_id == category)
    query = _filter_item_owners(query, owner, owner_member_id)
    if location is not None:
        query = query.filter(func.lower(Item.location) == location.lower())
    if status is not None:
        query = query.filter(Item.status == status)
    else:
        query = query.filter(Item.status != "moved")

    if in_stock:
        query = query.filter(Item.status.not_in(DEPLETED_ITEM_STATUSES))
    query = query.order_by(Item.id)
    if limit is not None:
        query = query.limit(limit)
    if offset:
        query = query.offset(offset)
    return query.all()


# Reminders list "expiring soon" first, then "expired"; each by id.
REMINDER_STATUSES = ("expiring soon", "expired")


def get_reminder_items(db: Session) -> list[Item]:
    """Items that are expiring soon or expired: one refresh, one query (#48)."""
    ensure_fresh_statuses(db)
    return (
        db.query(Item)
        .options(selectinload(Item.owner_member), selectinload(Item.holds))
        .filter(Item.status.in_(REMINDER_STATUSES))
        .order_by(case((Item.status == REMINDER_STATUSES[0], 0), else_=1), Item.id)
        .all()
    )


def search_items(
    db: Session,
    keyword: str,
    *,
    category: Optional[int] = None,
    owner: Optional[str] = None,
    owner_member_id: int | None = None,
    location: Optional[str] = None,
    status: Optional[str] = None,
) -> list[Item]:
    """Return stock items matching a keyword and optional filters."""
    ensure_fresh_statuses(db)

    from stock_manager.api.text_search import contains_ci

    query = (
        db.query(Item)
        .outerjoin(Item.category)
        .outerjoin(Item.owner_member)
        .options(contains_eager(Item.owner_member), selectinload(Item.holds))
        .filter(
            contains_ci(Item.name, keyword)
            | contains_ci(Item.label, keyword)
            | contains_ci(Category.name, keyword)
            | contains_ci(Item.owner, keyword)
            | contains_ci(HouseholdMember.name, keyword)
            | contains_ci(Item.location, keyword)
            | contains_ci(func.coalesce(Item.notes, ""), keyword)
        )
    )

    query = _filter_item_owners(query, owner, owner_member_id)
    if location is not None:
        query = query.filter(func.lower(Item.location) == location.lower())
    if category is not None:
        query = query.filter(Item.category_id == category)
    if status is not None:
        query = query.filter(Item.status == status)
    else:
        query = query.filter(Item.status != "moved")

    return query.order_by(Item.id).all()


def get_item(db: Session, item_id: int, *, for_update: bool = False) -> Optional[Item]:
    """Return one stock item by id."""
    if not 0 < item_id <= 2**63 - 1:
        return None
    query = db.query(Item).filter(Item.id == item_id)
    return (query.with_for_update().populate_existing() if for_update else query).first()


def calculate_current_expiration_date(item_data: dict) -> str:
    """Determine the effective expiration date for new stock items."""
    opened_date = item_data.get("opened_date")
    opened_expiration = item_data.get("opened_expiration_date")
    unopened_expiration = item_data.get("unopened_expiration_date", "infinite")

    if not opened_date or not opened_expiration or opened_expiration == "infinite":
        return unopened_expiration
    if unopened_expiration == "infinite":
        return opened_expiration
    return min(unopened_expiration, opened_expiration)


def derive_item_dates_and_status(
    data: dict, db: Session, *, validate_purchase_date: bool = True,
) -> dict:
    """Validate the input dates and compute the effective date and stock status."""
    purchase_date = data.get("purchase_date")
    unopened_expiration = data.get("unopened_expiration_date", "infinite")
    if (
        validate_purchase_date and purchase_date and unopened_expiration != "infinite"
        and unopened_expiration < purchase_date
    ):
        raise APIError(
            422, "expiration_before_purchase", "Unopened expiration date precedes purchase date"
        )

    opened_date = data.get("opened_date")
    opened_expiration = data.get("opened_expiration_date")
    if (
        opened_date and opened_expiration and opened_expiration != "infinite"
        and opened_expiration < opened_date
    ):
        raise APIError(
            422, "opened_expiration_before_opened", "Opened expiration date precedes opening date"
        )

    expiration = calculate_current_expiration_date(data)
    return {
        "current_expiration_date": expiration,
        "status": calculate_item_status(data["quantity_value"], expiration, db),
    }


def prepare_item_data(db: Session, data: dict) -> dict:
    """Derive expiration and status, then fill in a missing purchase date."""
    item_data = {**data, **derive_item_dates_and_status(data, db)}
    if item_data.get("purchase_date") is None:
        item_data["purchase_date"] = household_today(db).isoformat()
    return item_data


def _with_stock_quantity(data: dict) -> dict:
    quantity = data.get("quantity_value")
    if quantity is None:
        return data
    return {**data, "quantity_value": quantize_stock_quantity(quantity)}


@activity.audited()
def create_item(db: Session, item_data: dict, *, commit: bool = True, member=None, operation_id=None) -> Item:
    """Create a stock item, leaving the transaction open when requested."""
    item = Item(**_with_stock_quantity(item_data))
    db.add(item)
    if commit:
        db.commit()
        db.refresh(item)
    else:
        db.flush()
    return item


@activity.audited()
def update_item(db: Session, item_id: int, item_data: dict, *, member=None, operation_id=None) -> Optional[Item]:
    """Update an existing stock item."""
    item = db.query(Item).filter(Item.id == item_id).first()
    if item is None:
        return None

    for key, value in _with_stock_quantity(item_data).items():
        setattr(item, key, value)

    db.commit()
    db.refresh(item)
    return item


def move_item(db: Session, item_id: int, data: MoveRequest, auth: AuthContext, operation_id: str) -> int:
    from stock_manager.api.item_owners import resolve_item_owner

    source_id = current_space(db)
    with target_space(db, auth, data.target_space_id) as target_member:
        with use_space(db, source_id):
            source = get_item(db, item_id, for_update=True)
            if source is None:
                raise APIError(404, "item_not_found", "Item not found")
            if source.status in DEPLETED_ITEM_STATUSES or source.quantity_value <= 0:
                raise APIError(409, "item_not_movable", "Item is already consumed or moved")
            try:
                quantity = source.quantity_value if data.quantity_value is None else quantize_stock_quantity(
                    data.quantity_value,
                )
            except ValueError:
                raise APIError(422, "move_quantity_invalid", "Move quantity must be positive and available")
            if not 0 < quantity <= source.quantity_value:
                raise APIError(422, "move_quantity_invalid", "Move quantity must be positive and available")
            slug = source.category.slug
            fields = {name: getattr(source, name) for name in (
                *PREFERENCE_FIELDS, "name", "label", "quantity_unit", "purchase_date", "opened_date",
                "current_expiration_date", "unopened_expiration_date", "opened_expiration_date",
            )}
            source.quantity_value -= quantity
            if source.quantity_value == 0:
                source.status = "moved"
            else:
                source.status = calculate_item_status(source.quantity_value, source.current_expiration_date, db)
            activity.record(
                db, member=auth.member, action="item.move", entity_type="item", entity_id=source.id,
                changes={"quantity": quantity, "remaining_quantity": source.quantity_value},
                operation_id=operation_id,
            )
            db.flush()

        if data.category_id is None:
            category = get_category_by_slug(db, slug) or get_default_uncategorized(db)
        else:
            category = get_category(db, data.category_id)
            if category is None:
                raise APIError(422, "invalid_category", "Category not found")
        try:
            owner = resolve_item_owner(db, {"owner_member_id": data.owner_member_id})
        except APIError as exc:
            if exc.code != "member_invalid":
                raise
            raise APIError(422, "member_invalid", "Member is unknown or archived") from exc
        item = Item(
            **fields, **owner, quantity_value=quantity, location=data.location,
            category_id=category.id, created_by_member_id=target_member.id,
            status=calculate_item_status(quantity, fields["current_expiration_date"], db),
        )
        db.add(item)
        db.flush()
        copied_id = item.id
        activity.record(db, member=target_member, action="item.move", entity_type="item", entity_id=copied_id,
                        changes={"quantity": quantity}, operation_id=operation_id)
    db.commit()
    return copied_id


def deduct_item_quantity(
    db: Session, item_id: int, quantity: Decimal | float, *, recipe_only: bool = False,
) -> tuple[Item | None, bool]:
    """Attempt a guarded deduction and read the current row in the caller's transaction."""
    quantity = quantize_stock_quantity(quantity)
    if quantity <= 0:
        raise ValueError("Consumption quantity must be positive and finite")

    stock = db.query(Item).filter(
        Item.id == item_id,
        Item.space_id == current_space(db),
        Item.deleted_at.is_(None),
        Item.quantity_value >= quantity,
        Item.status.not_in(DEPLETED_ITEM_STATUSES),
    )
    if recipe_only:
        stock = stock.filter(Item.category.has(Category.recipe_usage != RECIPE_USAGE_NEVER))
    # SQLite evaluates Numeric arithmetic as floats. Keep stored results at scale.
    deducted = stock.update(
        {Item.quantity_value: func.round(Item.quantity_value - quantity, 3)},
        synchronize_session=False,
    ) == 1

    # Read the current row even if the session already held a stale snapshot.
    item = db.query(Item).filter(Item.id == item_id).populate_existing().with_for_update().first()
    if deducted:
        previous = activity.snapshot(item)
        previous["quantity_value"] += quantity
        item.status = calculate_item_status(item.quantity_value, item.current_expiration_date, db)
        activity.note(
            db, "item", item.id, before=previous, after=activity.snapshot(item), action="item.consume",
            extra={"quantity": quantity, "remaining_quantity": item.quantity_value},
        )
    return item, deducted


def _add_stock_to_restock(
    db: Session, item: Item, quantity: Decimal | float, *, source_item_id: int | None,
) -> RestockItem:
    """Queue a restock row for the caller to commit."""
    restock = RestockItem(
        name=item.name,
        label=item.label,
        category_id=item.category_id,
        quantity_value=quantize_stock_quantity(quantity),
        quantity_unit=item.quantity_unit,
        source_item_id=source_item_id,
        status="pending",
        notes=item.notes,
    )
    db.add(restock)
    return restock


@activity.audited()
def consume_item(
    db: Session,
    item_id: int,
    quantity: Decimal | float,
    add_to_restock: bool = False,
    *,
    expected_quantity_value: Decimal | None = None,
    expected_quantity_unit: str | None = None,
    member=None, operation_id=None,
) -> Optional[dict]:
    """Deduct stock and optionally queue the consumed amount for restock."""
    try:
        if expected_quantity_value is not None or expected_quantity_unit is not None:
            lock_quantity_row(db, Item, item_id)
            current = db.query(Item).filter(Item.id == item_id).populate_existing().with_for_update().first()
            if current is None:
                db.rollback()
                return None
            if expected_quantity_value is not None:
                check_expected_quantity(current, expected_quantity_value)
            if expected_quantity_unit is not None:
                check_expected_quantity_unit(current, expected_quantity_unit)

        item, deducted = deduct_item_quantity(db, item_id, quantity)
        if item is None:
            db.rollback()
            return None
        if not deducted:
            if item.status in DEPLETED_ITEM_STATUSES or item.quantity_value <= 0:
                raise APIError(409, "item_already_consumed", "Item is already consumed")
            raise APIError(
                422, "consume_exceeds_stock", "Consumption quantity exceeds available stock",
                available=float(item.quantity_value),
            )

        restock = (
            _add_stock_to_restock(db, item, quantity, source_item_id=item.id)
            if add_to_restock else None
        )
        db.commit()
    except Exception:
        db.rollback()
        raise

    return {"item": item, "restock_item": restock}


@activity.audited()
def delete_item(db: Session, item_id: int, *, add_to_restock: bool = False, member=None, operation_id=None) -> bool:
    """Delete stock, clear references, and optionally queue restock atomically."""
    try:
        stock = db.query(Item).filter(Item.space_id == current_space(db), Item.id == item_id)
        item = stock.populate_existing().with_for_update().first()
        if item is None:
            db.rollback()
            return False

        references = db.query(RestockItem).filter(RestockItem.space_id == current_space(db), RestockItem.source_item_id == item_id)
        activity.note_bulk_change(db, references.all(), {"source_item_id": None})
        references.update({RestockItem.source_item_id: None})
        item.deleted_at = utcnow()
        item.deleted_by_member_id = activity.actor_member_id(member)
        if add_to_restock and item.quantity_value > 0:
            _add_stock_to_restock(db, item, item.quantity_value, source_item_id=None)
        db.commit()
    except Exception:
        db.rollback()
        raise
    return True


@activity.audited()
def delete_items_by_statuses(db: Session, statuses: list[str], *, member=None, operation_id=None) -> int:
    """Delete items matching the given statuses."""
    if not statuses:
        return 0

    ensure_fresh_statuses(db)

    items = db.query(Item).filter(Item.status.in_(statuses)).with_for_update().all()
    item_ids = [item.id for item in items]

    if not item_ids:
        return 0

    # Detach linked restock rows immediately, including rows already in trash.
    references = db.query(RestockItem).filter(RestockItem.space_id == current_space(db), RestockItem.source_item_id.in_(item_ids))
    activity.note_bulk_change(db, references.all(), {"source_item_id": None})
    references.update({RestockItem.source_item_id: None}, synchronize_session=False)
    deleted_at = utcnow()
    member_id = activity.actor_member_id(member)
    for item in items:
        item.deleted_at = deleted_at
        item.deleted_by_member_id = member_id
    db.commit()
    return len(items)


# ─── Restock Items ───────────────────────────────────────────────


def get_restock_items(
    db: Session,
    *,
    status: Optional[str] = None,
    shopping_checked: Optional[bool] = None,
    needed_now: bool | None = None,
    limit: Optional[int] = None,
    offset: int = 0,
    load_source_names: bool = False,
) -> list[RestockItem]:
    """Return restock items that match the optional status and shopping filters."""
    query = db.query(RestockItem).options(selectinload(RestockItem.category))
    if load_source_names:
        query = query.options(joinedload(RestockItem.source_item).load_only(Item.name))
    if status is not None:
        query = query.filter(RestockItem.status == status)
    if shopping_checked is not None:
        checked_at = RestockItem.shopping_checked_at
        query = query.filter(checked_at.is_not(None) if shopping_checked else checked_at.is_(None))

    urgent = (RestockItem.status == "pending") & RestockItem.needed_now_at.is_not(None)
    if needed_now is not None:
        query = query.filter(urgent if needed_now else ~urgent)
    query = query.order_by(RestockItem.status == "done", urgent.desc(), RestockItem.id)
    if limit is not None:
        query = query.limit(limit)
    if offset:
        query = query.offset(offset)
    return query.all()


def find_restock_duplicates(db: Session, name: str) -> dict:
    """Return pending restock items with the same or a synonym name (#18).

    Matching uses the same rule as "missing ingredients to restock": two names
    match when their synonym-normalized, lower-cased forms are equal. There is
    no substring matching, so "egg" does not match "eggplant". Read-only.
    """
    # Imported here: recipe_services imports this module.
    from stock_manager.api.recipe_services import _normalize_name

    query = name.strip()
    key = _normalize_name(query).lower()
    pending = (
        db.query(RestockItem)
        .options(selectinload(RestockItem.category), joinedload(RestockItem.source_item).load_only(Item.name))
        .filter(RestockItem.status == "pending")
        .order_by(RestockItem.id)
    )
    candidates = []
    for item in pending:
        if _normalize_name(item.name).lower() != key:
            continue
        same_name = item.name.strip().lower() == query.lower()
        candidates.append({"item": item, "match_reason": "same_name" if same_name else "synonym"})
    return {"query": query, "normalized_name": _normalize_name(query), "candidates": candidates}


def get_restock_item(db: Session, item_id: int) -> Optional[RestockItem]:
    """Return one restock item by id."""
    return db.query(RestockItem).filter(RestockItem.id == item_id).first()


@activity.audited()
def create_restock_item(db: Session, item_data: dict, *, member=None, operation_id=None) -> RestockItem:
    """Create a new restock item."""
    fields = _with_stock_quantity(item_data).copy()
    if fields.pop("needed_now", False):
        fields["needed_now_at"] = utcnow()
    if fields.get("unit_source") == "stored":
        fields["unit_source"] = None
    item = RestockItem(**fields)
    db.add(item)
    db.commit()
    db.refresh(item)
    return item


def lock_quantity_row(db: Session, model, item_id: int) -> None:
    # SQLite 忽略 FOR UPDATE，先在本事务获取写锁，再读取用于比较的数量。
    if db.get_bind().dialect.name == "sqlite" and 0 < item_id <= 2**63 - 1:
        db.query(model).filter(model.id == item_id, model.space_id == current_space(db),
                               model.deleted_at.is_(None)).update(
            {model.updated_at: model.updated_at}, synchronize_session=False,
        )


def _quantity_changed(item: Item | RestockItem) -> APIError:
    code = "item_quantity_changed" if isinstance(item, Item) else "restock_quantity_changed"
    return APIError(
        409, code, "Quantity changed since the last read",
        quantity=float(item.quantity_value) if item.quantity_value is not None else None,
        unit=item.quantity_unit,
    )


def check_expected_quantity(item: Item | RestockItem, expected: Decimal | None) -> None:
    if item.quantity_value != expected:
        raise _quantity_changed(item)


def check_expected_quantity_unit(item: Item | RestockItem, expected: str | None) -> None:
    if item.quantity_unit != expected:
        raise _quantity_changed(item)


def check_restock_expectations(item: RestockItem, fields: dict) -> None:
    if "expected_quantity_value" in fields:
        check_expected_quantity(item, fields["expected_quantity_value"])
    if "expected_quantity_unit" in fields:
        check_expected_quantity_unit(item, fields["expected_quantity_unit"])


def lock_restock_item(db: Session, item_id: int) -> RestockItem | None:
    lock_quantity_row(db, RestockItem, item_id)
    return db.query(RestockItem).filter(RestockItem.id == item_id).with_for_update().populate_existing().first()


@activity.audited()
def update_restock_item(
    db: Session, item_id: int, item_data: dict, *, member=None, operation_id=None,
) -> Optional[RestockItem]:
    """Update a restock item."""
    item = lock_restock_item(db, item_id)
    if item is None:
        return None

    fields = _with_stock_quantity(item_data).copy()
    if "expected_quantity_value" in fields or "expected_quantity_unit" in fields:
        if item.status == "done":
            raise RestockAlreadyDoneError(item_id)
        check_restock_expectations(item, fields)
        fields.pop("expected_quantity_value", None)
        fields.pop("expected_quantity_unit", None)
    if fields.get("unit_source") == "stored" or (
        "unit_source" not in fields
        and "quantity_unit" in fields
        and fields["quantity_unit"] != item.quantity_unit
    ):
        fields["unit_source"] = None
    if "needed_now" in fields:
        if item.status == "done":
            raise RestockAlreadyDoneError(item_id)
        needed_now = fields.pop("needed_now")
        item.needed_now_at = (item.needed_now_at or utcnow()) if needed_now else None
    for key, value in fields.items():
        setattr(item, key, value)

    # Handle done_at
    if item_data.get("status") == "done" and item.done_at is None:
        item.done_at = utcnow()
    elif item_data.get("status") == "pending":
        item.done_at = None

    db.commit()
    db.refresh(item)
    return item


def mark_restock_item_done(db: Session, item_id: int) -> bool:
    """Mark a restock item as done."""
    item = db.query(RestockItem).filter(RestockItem.id == item_id).first()
    if item is None or item.status == "done":
        return False

    item.status = "done"
    item.done_at = utcnow()
    db.commit()
    return True


def update_restock_item_quantity(db: Session, item_id: int, quantity: Decimal | float) -> bool:
    """Update the remaining quantity for a pending restock item."""
    item = db.query(RestockItem).filter(
        RestockItem.id == item_id,
        RestockItem.status == "pending",
    ).first()
    if item is None:
        return False

    item.quantity_value = quantize_stock_quantity(quantity)
    db.commit()
    return True


class RestockAlreadyDoneError(Exception):
    """Raised when a restock item is no longer pending (already done)."""


def apply_restock_purchase(
    db: Session,
    restock_item: RestockItem,
    purchased_quantity: Decimal | float,
    stock_data: dict,
    *,
    drop_remaining: bool = False,
) -> Item:
    """Add a purchase to stock and update restock in the caller's transaction.

    The restock row is updated with a guarded UPDATE (still pending, quantity
    and unit unchanged since they were read), so a repeated or concurrent request cannot
    add the same purchase twice. The caller manages commit and rollback.

    Raises:
        RestockAlreadyDoneError: the item is done, or changed since it was read.
    """
    purchased_quantity = quantize_stock_quantity(purchased_quantity)
    observed_qty = restock_item.quantity_value
    original_qty = observed_qty or purchased_quantity
    remaining = original_qty - purchased_quantity

    guard = db.query(RestockItem).filter(
        RestockItem.id == restock_item.id,
        RestockItem.space_id == current_space(db),
        RestockItem.deleted_at.is_(None),
        RestockItem.status == "pending",
    )
    if observed_qty is None:
        guard = guard.filter(RestockItem.quantity_value.is_(None))
    else:
        guard = guard.filter(RestockItem.quantity_value == observed_qty)

    observed_unit = restock_item.quantity_unit
    unit = RestockItem.quantity_unit
    if observed_unit is None:
        guard = guard.filter(unit.is_(None))
    elif db.get_bind().dialect.name in ("mysql", "mariadb"):
        # 单位匹配需区分大小写和尾部空格。
        guard = guard.filter(cast(unit, BINARY) == observed_unit.encode("utf-8"))
    else:
        guard = guard.filter(unit == observed_unit)

    if remaining > 0 and not drop_remaining:
        # The rest still has to be bought, so it goes back on the shopping list.
        values = {RestockItem.quantity_value: remaining, RestockItem.shopping_checked_at: None}
    else:
        values = {RestockItem.status: "done", RestockItem.done_at: utcnow()}

    updated = guard.update(values, synchronize_session=False)
    if updated != 1:
        raise RestockAlreadyDoneError(restock_item.id)

    if activity.active(db):
        previous = activity.snapshot(restock_item)
        activity.note(
            db, "restock", restock_item.id, before=previous,
            after={**previous, **{column.key: value for column, value in values.items()}},
            action="restock.done",
        )
    if restock_item.source_item_id is not None:
        source = get_item(db, restock_item.source_item_id)
        if source is not None:
            preferences = {name: getattr(source, name) for name in PREFERENCE_FIELDS}
            if source.quantity_unit != stock_data["quantity_unit"]:
                preferences.update(daily_usage=None, restock_quantity=None)
            stock_data = {**stock_data, **preferences}
    stock_item = create_item(db, stock_data, commit=False)
    db.expire(restock_item)
    return stock_item


@activity.audited()
def complete_restock_purchase(
    db: Session,
    restock_item: RestockItem,
    purchased_quantity: Decimal | float,
    stock_data: dict,
    *,
    drop_remaining: bool = False,
    member=None, operation_id=None,
) -> Item:
    """Commit a standalone restock purchase or roll back both writes."""
    try:
        stock_item = apply_restock_purchase(
            db, restock_item, purchased_quantity, stock_data, drop_remaining=drop_remaining,
        )
        db.commit()
    except Exception:
        db.rollback()
        raise

    db.refresh(stock_item)
    return stock_item


@activity.audited()
def set_restock_shopping_checked(db: Session, item_id: int, checked: bool, *, member=None, operation_id=None) -> Optional[RestockItem]:
    """Check or uncheck a pending restock item while shopping (#22).

    Checking keeps the first check time; repeating either call changes nothing.
    It never touches stock or `status`.

    Raises:
        RestockAlreadyDoneError: the item is done.
    """
    item = get_restock_item(db, item_id)
    if item is None:
        return None
    if item.status == "done":
        raise RestockAlreadyDoneError(item_id)
    if checked and item.shopping_checked_at is None:
        item.shopping_checked_at = utcnow()
    elif not checked:
        item.shopping_checked_at = None
    if db.is_modified(item):
        db.commit()
        db.refresh(item)
    return item


@activity.audited()
def delete_restock_item(db: Session, item_id: int, *, member=None, operation_id=None) -> bool:
    """Delete a restock item."""
    item = db.query(RestockItem).filter(RestockItem.id == item_id).with_for_update().first()
    if item is None:
        return False

    item.deleted_at = utcnow()
    item.deleted_by_member_id = activity.actor_member_id(member)
    db.commit()
    return True


@activity.audited()
def delete_restock_items_by_status(db: Session, status: str, *, member=None, operation_id=None) -> int:
    """Delete restock items by status."""
    rows = db.query(RestockItem).filter(RestockItem.status == status).with_for_update().all()
    deleted_at = utcnow()
    member_id = activity.actor_member_id(member)
    for item in rows:
        item.deleted_at = deleted_at
        item.deleted_by_member_id = member_id
    db.commit()
    return len(rows)


# ─── Settings ────────────────────────────────────────────────────


DEFAULT_SETTINGS = {"expiration_reminder_days": "2"}


def get_settings(db: Session) -> dict[str, str]:
    """Return current settings. Old rows such as `default_database` may be
    included; SettingResponse returns only the known keys."""
    settings = dict(DEFAULT_SETTINGS)
    for row in db.query(Setting):
        settings[row.key] = row.value
    return settings


@activity.audited()
def update_settings(
    db: Session, settings: dict[str, str], *, kitchen_equipment: list[str] | None = None,
    member=None, operation_id=None,
) -> dict[str, str]:
    """Update settings and return the current state."""
    if kitchen_equipment is not None:
        validate_equipment_codes(kitchen_equipment)
        settings = {**settings, EQUIPMENT_CONFIGURED_KEY: "1"}
        current_codes = {row.code: row for row in db.scalars(select(HouseholdEquipment))}
        wanted = set(kitchen_equipment)
        for code in current_codes.keys() - wanted:
            db.delete(current_codes[code])
        db.add_all(HouseholdEquipment(code=code) for code in catalog_order(list(wanted - current_codes.keys())))

    now = utcnow()

    for key, value in settings.items():
        if value is None:
            continue
        existing = db.query(Setting).filter(Setting.key == key).first()
        if value == "":
            # An empty value clears an optional setting (#65).
            if existing:
                db.delete(existing)
            continue
        if existing:
            existing.value = str(value)
            existing.updated_at = now
        else:
            db.add(Setting(key=key, value=str(value), updated_at=now))

    if {"expiration_reminder_days", "default_timezone"} & settings.keys():
        db.flush()
        refresh_item_statuses(db, commit=False)
    db.commit()
    return get_settings(db)

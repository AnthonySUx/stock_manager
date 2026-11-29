"""Transaction-scoped activity logging for household writes."""

from dataclasses import dataclass, field
from datetime import date, datetime
from decimal import Decimal
from functools import wraps
from inspect import signature
from uuid import uuid4

from sqlalchemy import event, inspect
from sqlalchemy.orm import Session

from stock_manager.api.models import ActivityLog, HouseholdMember, utcnow

_ENTITIES = {
    "items": "item",
    "restock_items": "restock",
    "recipes": "recipe",
    "recipe_ingredients": "recipe_ingredient",
    "recipe_steps": "recipe_step",
    "recipe_equipment": "recipe_equipment",
    "recipe_favorites": "recipe_favorite",
    "recipe_usage_history": "recipe_usage",
    "recipe_photos": "recipe_photo",
    "product_note_photos": "note_photo",
    "household_members": "member",
    "meals": "meal",
    "meal_entries": "meal_entry",
    "meal_wishes": "wish",
    "meal_wish_votes": "wish_vote",
    "meal_entry_votes": "meal_entry_vote",
    "categories": "category",
    "settings": "setting",
    "household_equipment": "household_equipment",
}
_PHOTOS = {"recipe_photo", "note_photo"}
_PRIVATE_FIELDS = {"pin", "pin_hash", "current_pin", "token", "api_token", "bytes", "metadata_json"}
_TEXT_FIELDS = {"note", "notes", "text", "caption", "description", "instruction", "raw_markdown"}
_SCOPE = "household_activity"


def new_operation_id() -> str:
    return str(uuid4())


@dataclass(frozen=True)
class Actor:
    member: HouseholdMember | None
    operation_id: str


def actor_member_id(member: HouseholdMember | None) -> int | None:
    return member.id if member is not None else None


def _json_value(value, key: str = ""):
    if isinstance(value, Decimal):
        return float(value)
    if isinstance(value, (date, datetime)):
        return value.isoformat()
    if isinstance(value, dict):
        return {k: _json_value(v, k) for k, v in value.items() if k not in _PRIVATE_FIELDS}
    if isinstance(value, (list, tuple)):
        return [_json_value(v, key) for v in value]
    if isinstance(value, str) and key in _TEXT_FIELDS:
        return value[:200]
    return value


def record(
    db: Session, *, member: HouseholdMember | None = None, action: str, entity_type: str,
    entity_id: int | str, changes: dict, operation_id: str, source: str = "app",
) -> None:
    """Append a log row as part of the caller's transaction."""
    db.add(ActivityLog(
        member_id=actor_member_id(member), action=action, entity_type=entity_type,
        entity_id=str(entity_id), changes=_json_value(changes), operation_id=operation_id,
        source=source, occurred_at=utcnow(),
    ))


@dataclass
class _Change:
    before: dict | None
    after: dict | None
    action: str | None = None
    extra: dict = field(default_factory=dict)


@dataclass
class _Operation:
    member: HouseholdMember | None
    operation_id: str
    source: str
    actions: dict[str, str]
    changes: dict[tuple[str, str], _Change] = field(default_factory=dict)
    flushing: list = field(default_factory=list)
    committing: bool = False


def audited(**actions):
    """Collect affected records while a write service owns the transaction."""
    def decorate(function):
        parameters = signature(function)

        @wraps(function)
        def wrapped(*args, **kwargs):
            values = parameters.bind(*args, **kwargs).arguments
            db = values["db"]
            if _SCOPE in db.info:
                return function(*args, **kwargs)
            actor = values.get("actor")
            member = actor.member if actor is not None else values.get("member")
            requested_id = actor.operation_id if actor is not None else values.get("operation_id")
            db.info[_SCOPE] = _Operation(
                member, requested_id or new_operation_id(), "app" if requested_id else "system", actions,
            )
            try:
                return function(*args, **kwargs)
            except Exception:
                db.rollback()
                raise
            finally:
                db.info.pop(_SCOPE, None)

        return wrapped
    return decorate


def active(db: Session) -> bool:
    return _SCOPE in db.info


def snapshot(row) -> dict:
    return {column.key: getattr(row, column.key) for column in inspect(row).mapper.column_attrs
            if column.key not in _PRIVATE_FIELDS}


def entity_key(row) -> str:
    return ":".join(str(getattr(row, column.key)) for column in inspect(row).mapper.primary_key)


def note(
    db: Session, entity_type: str, entity_id: str | int, *,
    before: dict | None = None, after: dict | None = None, action: str | None = None,
    extra: dict | None = None,
) -> None:
    operation = db.info.get(_SCOPE)
    if operation is None:
        return
    key = (entity_type, str(entity_id))
    change = operation.changes.get(key)
    if change is None:
        operation.changes[key] = _Change(before, after, action, extra or {})
        return
    change.after = after
    if action is not None:
        change.action = action
    if extra:
        change.extra.update(extra)


def note_deleted(db: Session, rows) -> None:
    for row in rows:
        note(db, _ENTITIES[row.__tablename__], entity_key(row), before=snapshot(row))


def note_bulk_change(db: Session, rows, values: dict) -> None:
    for row in rows:
        previous = snapshot(row)
        note(db, _ENTITIES[row.__tablename__], entity_key(row), before=previous, after={**previous, **values})


@event.listens_for(Session, "before_flush")
def _capture_writes(db, flush_context, instances):
    operation = db.info.get(_SCOPE)
    if operation is None:
        return
    for row in db.new:
        entity_type = _ENTITIES.get(getattr(row, "__tablename__", ""))
        if hasattr(row, "created_by_member_id") and (
            row.created_by_member_id is None and operation.member is not None
        ):
            row.created_by_member_id = operation.member.id
        if getattr(row, "__tablename__", "") == "recipe_usage_history" and row.event_type == "cooked":
            row.cooked_by_member_id = actor_member_id(operation.member)
            # The cooking service records this history row as recipe.cook.
            continue
        if entity_type is not None:
            operation.flushing.append((row, entity_type, None, False, None))
    for row in db.deleted:
        entity_type = _ENTITIES.get(getattr(row, "__tablename__", ""))
        if entity_type is not None:
            operation.flushing.append((row, entity_type, snapshot(row), True, None))
    for row in db.dirty:
        entity_type = _ENTITIES.get(getattr(row, "__tablename__", ""))
        if entity_type is None or row in db.deleted or not db.is_modified(row, include_collections=False):
            continue
        before = snapshot(row)
        attrs = inspect(row).attrs
        for key in before:
            history = attrs[key].history
            if history.deleted:
                before[key] = history.deleted[0]
        action = None
        if entity_type == "member" and attrs.pin_hash.history.has_changes():
            action = "member.pin_set" if row.pin_hash is not None else "member.pin_clear"
            before["has_pin"] = any(value is not None for value in attrs.pin_hash.history.deleted)
        operation.flushing.append((row, entity_type, before, False, action))


@event.listens_for(Session, "after_flush_postexec")
def _capture_stored_values(db, flush_context):
    operation = db.info.get(_SCOPE)
    if operation is None:
        return
    for row, entity_type, before, deleted, action in operation.flushing:
        after = None if deleted else snapshot(row)
        if action and after is not None:
            after["has_pin"] = row.has_pin
        note(db, entity_type, entity_key(row), before=before, after=after, action=action)
    operation.flushing.clear()
    if operation.committing:
        _write_activity(db, operation)


@event.listens_for(Session, "before_commit")
def _prepare_activity(db):
    operation = db.info.get(_SCOPE)
    if operation is None:
        return
    operation.committing = True
    if not (db.new or db.dirty or db.deleted):
        _write_activity(db, operation)


def _write_activity(db, operation):
    for (entity_type, entity_id), change in operation.changes.items():
        if change.before is None and change.after is None:
            continue
        if change.before is None or change.after is None:
            verb = "create" if change.before is None else "delete"
            fields = change.after if change.before is None else change.before
        else:
            verb = "update"
            fields = {
                key: [change.before.get(key), value] for key, value in change.after.items()
                if key != "updated_at" and change.before.get(key) != value
            }
        if not fields and not change.extra and change.action is None:
            continue
        if entity_type in _PHOTOS:
            fields = change.after if change.after is not None else change.before
            fields = {"id": fields["id"], "sha256": fields["sha256"]}
        record(
            db, member=operation.member, operation_id=operation.operation_id, source=operation.source,
            action=change.action or operation.actions.get(entity_type, f"{entity_type}.{verb}"),
            entity_type=entity_type, entity_id=entity_id, changes={**fields, **change.extra},
        )
    operation.changes.clear()


@event.listens_for(Session, "after_rollback")
def _reset_activity(db):
    operation = db.info.get(_SCOPE)
    if operation is not None:
        operation.changes.clear()
        operation.flushing.clear()
        operation.committing = False

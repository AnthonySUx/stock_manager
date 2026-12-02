"""Transaction-scoped activity logging for household writes."""

from collections import defaultdict
from dataclasses import dataclass, field
from datetime import date, datetime
from decimal import Decimal
from functools import wraps
from inspect import signature
from uuid import uuid4

from sqlalchemy import event, inspect, select
from sqlalchemy.orm import Session

from stock_manager.api.models import ActivityLog, HouseholdMember, Recipe, RecipeEquipment, RecipeIngredient, RecipeStep, Trashable, utcnow

_ENTITIES = {
    "ai_jobs": "ai_job",
    "dining_notes": "dining_note",
    "dining_note_photos": "dining_note_photo",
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
_PHOTOS = {"recipe_photo", "note_photo", "dining_note_photo"}
_AI_JOB_FIELDS = ("id", "kind", "status")
_RECIPE_CHILDREN = {
    "recipe_ingredient": ("ingredients", RecipeIngredient, "sort_order"),
    "recipe_step": ("steps", RecipeStep, "step_number"),
    "recipe_equipment": ("equipment", RecipeEquipment, "id"),
}
_RECIPE_CHILD_INTERNAL_FIELDS = {
    "id", "recipe_id", "created_at", "updated_at", "concept_id", "form_id", "lexicon_version",
}
_PRIVATE_FIELDS = {"pin", "pin_hash", "current_pin", "token", "api_token", "bytes", "metadata_json", "space_id", "account_id", "joined_at", "deleted_at", "deleted_by_member_id"}
_TEXT_FIELDS = {"note", "notes", "text", "caption", "description", "instruction", "raw_markdown", "taste_notes"}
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
    entity_id: int | str, changes: dict, operation_id: str, source: str = "app", space_id: int | None = None,
) -> None:
    """Append a log row as part of the caller's transaction."""
    if entity_type != "account" and space_id is None:
        space_id = db.info["space_id"]
    db.add(ActivityLog(
        space_id=space_id,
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
    if getattr(row, "__tablename__", None) == "ai_jobs":
        return {key: getattr(row, key) for key in _AI_JOB_FIELDS}
    return {column.key: getattr(row, column.key) for column in inspect(row).mapper.column_attrs
            if column.key not in _PRIVATE_FIELDS}


def entity_key(row) -> str:
    return ":".join(str(getattr(row, column.key)) for column in inspect(row).mapper.primary_key if column.key != "space_id")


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
        if isinstance(row, Trashable) and attrs.deleted_at.history.has_changes():
            if row.deleted_at is not None:
                operation.flushing.append((row, entity_type, before, True, None))
            else:
                operation.flushing.append((row, entity_type, None, False, f"{entity_type}.restore"))
            continue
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
        if entity_type == "member" and action and after is not None:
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


def _recipe_child_list(rows, order_key):
    return [
        {key: value for key, value in row.items() if key not in _RECIPE_CHILD_INTERNAL_FIELDS}
        for row in sorted(rows.values(), key=lambda row: (row[order_key], row["id"]))
    ]


def _merge_recipe_children(db, changes):
    for child_type, (list_key, model, order_key) in _RECIPE_CHILDREN.items():
        by_recipe = defaultdict(list)
        for (entity_type, _), change in changes.items():
            if entity_type != child_type:
                continue
            recipe_ids = {row["recipe_id"] for row in (change.before, change.after) if row is not None}
            for recipe_id in recipe_ids:
                by_recipe[recipe_id].append(change)
        if not by_recipe:
            continue

        # The final rows include unchanged siblings. Reverse the captured edits to get
        # the original list, including rows captured before a bulk delete.
        stored = defaultdict(dict)
        visible = select(Recipe.id).where(Recipe.id.in_(by_recipe), Recipe.deleted_at.is_(None))
        if db.info.get("space_id") is not None:
            visible = visible.where(Recipe.space_id == db.info["space_id"])
        statement = select(model.__table__).where(model.recipe_id.in_(visible)).with_for_update()
        for row in db.execute(statement).mappings():
            stored[row["recipe_id"]][row["id"]] = row
        for recipe_id, child_changes in by_recipe.items():
            after_rows = stored[recipe_id]
            before_rows = after_rows.copy()
            for change in child_changes:
                if change.after is not None and change.after["recipe_id"] == recipe_id:
                    before_rows.pop(change.after["id"], None)
            for change in child_changes:
                if change.before is not None and change.before["recipe_id"] == recipe_id:
                    before_rows[change.before["id"]] = change.before

            parent = changes.setdefault(("recipe", str(recipe_id)), _Change({}, {}))
            if parent.before is not None and (before_rows or parent.after is not None):
                parent.before[list_key] = _recipe_child_list(before_rows, order_key)
            if parent.after is not None and (after_rows or parent.before is not None):
                parent.after[list_key] = _recipe_child_list(after_rows, order_key)


def _write_activity(db, operation):
    _merge_recipe_children(db, operation.changes)
    for (entity_type, entity_id), change in operation.changes.items():
        if entity_type in _RECIPE_CHILDREN:
            continue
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
        elif entity_type == "ai_job":
            state = change.after if change.after is not None else change.before
            fields = {key: state[key] for key in _AI_JOB_FIELDS}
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

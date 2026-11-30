"""Resolve ownership for stock writes and purchases."""

from sqlalchemy.orm import Session

from stock_manager.api.errors import APIError
from stock_manager.api.members import get_active_member
from stock_manager.api.models import Item

OWNER_FIELDS = {"owner", "owner_member_id"}


def resolve_item_owner(
    db: Session,
    fields: dict,
    *,
    existing: Item | None = None,
    source: Item | None = None,
) -> dict:
    """Return the stock columns to change for the supplied ownership fields."""
    member_id = fields.get("owner_member_id")
    if "owner_member_id" in fields:
        if "owner" in fields:
            raise APIError(422, "item_owner_conflict", "Supply either owner or owner_member_id")
        if member_id is not None:
            if existing is None or member_id != existing.owner_member_id:
                get_active_member(db, member_id, for_update=True)
            return {"owner": "", "owner_member_id": member_id}
        if existing is not None:
            return {"owner_member_id": None}
        return {"owner": "", "owner_member_id": None}
    if "owner" in fields:
        name = (fields["owner"] or "").strip()
        if not name and existing is not None:
            return {"owner": ""}
        return {"owner": name, "owner_member_id": None}
    if existing is not None:
        return {}

    # A previous owner can be copied while active. Archived assignments stay
    # on their original items and do not carry over to newly purchased stock.
    if source is not None:
        member = source.owner_member
        if member is not None and not member.archived and (
            db.info.get("session_account_id") is None or member.account_id is not None
        ):
            return {"owner": "", "owner_member_id": source.owner_member_id}
        return {"owner": source.owner, "owner_member_id": None}
    return {"owner": "", "owner_member_id": None}

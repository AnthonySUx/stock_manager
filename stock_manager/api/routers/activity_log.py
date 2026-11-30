"""Paginated reads of the household activity log."""

import base64
import binascii
import json
from datetime import date, datetime
from typing import Annotated, Literal
from uuid import UUID

from fastapi import APIRouter, Depends, Query
from pydantic import BaseModel
from sqlalchemy import select, tuple_
from sqlalchemy.orm import Session

from stock_manager.api import localization
from stock_manager.api.db import get_session
from stock_manager.api.errors import APIError
from stock_manager.api.models import ActivityLog
from stock_manager.api.schemas import DateStr, ItemOwnerMember

router = APIRouter()


class ActivityResponse(BaseModel):
    id: int
    occurred_at: datetime
    operation_id: UUID
    member_id: int | None
    member: ItemOwnerMember | None
    source: Literal["app", "system"]
    action: str
    entity_type: str
    entity_id: int | str
    changes: dict


class ActivityPage(BaseModel):
    items: list[ActivityResponse]
    next_cursor: str | None


def _encode_cursor(row: ActivityLog) -> str:
    data = json.dumps([row.occurred_at.isoformat(), row.id], separators=(",", ":")).encode()
    return base64.urlsafe_b64encode(data).decode().rstrip("=")


def _decode_cursor(value: str) -> tuple[datetime, int]:
    try:
        data = base64.b64decode(value + "=" * (-len(value) % 4), altchars=b"-_", validate=True)
        if base64.urlsafe_b64encode(data).decode().rstrip("=") != value:
            raise ValueError
        stamp, row_id = json.loads(data)
        occurred = datetime.fromisoformat(stamp)
        if occurred.tzinfo is not None or type(row_id) is not int or not 0 < row_id <= 2**63 - 1:
            raise ValueError
        return occurred, row_id
    except (ValueError, TypeError, binascii.Error, UnicodeError):
        raise APIError(422, "activity_cursor_invalid", "Invalid activity cursor") from None


@router.get("", response_model=ActivityPage)
def list_activity(
    db: Annotated[Session, Depends(get_session)],
    start: Annotated[DateStr | None, Query(alias="from")] = None,
    end: Annotated[DateStr | None, Query(alias="to")] = None,
    member_id: Annotated[int | None, Query(gt=0, le=2**63 - 1)] = None,
    entity_type: Annotated[str | None, Query(max_length=50)] = None,
    entity_id: Annotated[str | None, Query(max_length=255)] = None,
    action: Annotated[str | None, Query(max_length=80)] = None,
    operation_id: UUID | None = None,
    limit: Annotated[int, Query(ge=1, le=100)] = 50,
    cursor: Annotated[str | None, Query(max_length=128)] = None,
):
    statement = select(ActivityLog).where(ActivityLog.entity_type != "space")
    first = date.fromisoformat(start) if start else None
    last = date.fromisoformat(end) if end else None
    if first and last and first > last:
        raise APIError(422, "activity_date_range_invalid", "Activity start date follows the end date")
    try:
        if first:
            low, _ = localization.household_day_utc_bounds(db, first)
            statement = statement.where(ActivityLog.occurred_at >= low)
        if last and last != date.max:
            _, high = localization.household_day_utc_bounds(db, last)
            statement = statement.where(ActivityLog.occurred_at < high)
    except OverflowError:
        raise APIError(422, "activity_date_range_invalid", "Activity date is out of range") from None

    for column, value in (
        (ActivityLog.member_id, member_id), (ActivityLog.entity_type, entity_type),
        (ActivityLog.entity_id, entity_id), (ActivityLog.action, action),
        (ActivityLog.operation_id, str(operation_id) if operation_id else None),
    ):
        if value is not None:
            statement = statement.where(column == value)
    if cursor is not None:
        occurred, row_id = _decode_cursor(cursor)
        statement = statement.where(tuple_(ActivityLog.occurred_at, ActivityLog.id) < (occurred, row_id))

    rows = list(db.scalars(statement.order_by(
        ActivityLog.occurred_at.desc(), ActivityLog.id.desc(),
    ).limit(limit + 1)))
    return ActivityPage(
        items=[ActivityResponse(
            id=row.id, occurred_at=row.occurred_at, operation_id=row.operation_id, member_id=row.member_id,
            member=row.member, source=row.source, action=row.action, entity_type=row.entity_type,
            entity_id=int(row.entity_id) if row.entity_id.isascii() and row.entity_id.isdecimal() else row.entity_id,
            changes=row.changes,
        ) for row in rows[:limit]],
        next_cursor=_encode_cursor(rows[limit - 1]) if len(rows) > limit else None,
    )

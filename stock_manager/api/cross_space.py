"""Authorization and request fields for writes into another space."""

from contextlib import contextmanager
from typing import Annotated

from fastapi import Depends
from pydantic import BaseModel
from sqlalchemy import select
from sqlalchemy.orm import Session

from stock_manager.api.auth import AuthContext, require_auth
from stock_manager.api.errors import APIError
from stock_manager.api.models import HouseholdMember
from stock_manager.api.space_scope import current_space, use_space

CrossSpaceAuth = Annotated[AuthContext, Depends(require_auth)]


class CrossSpaceRequest(BaseModel):
    target_space_id: int


@contextmanager
def target_space(db: Session, auth: AuthContext, target_id: int):
    """Use normal scoping while authorizing and writing to the destination."""
    source_id = current_space(db)
    if target_id == source_id:
        raise APIError(422, "target_space_invalid", "Target space must differ from the current space")

    # The source membership comes from the same scoped request's authentication.
    account_id = auth.member.account_id if auth.member is not None and auth.space_id == source_id else None
    if not 0 < target_id <= 2**31 - 1:
        raise APIError(404, "space_not_found", "Space not found")
    with use_space(db, target_id):
        member = db.scalar(select(HouseholdMember).where(
            HouseholdMember.account_id == account_id,
            HouseholdMember.account_id.is_not(None),
            HouseholdMember.archived_at.is_(None),
        ).with_for_update())
        if member is None:
            raise APIError(404, "space_not_found", "Space not found")
        yield member
        db.flush()

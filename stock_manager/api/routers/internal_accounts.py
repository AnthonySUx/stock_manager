"""Service-only account lookups for Pet Manager."""

import logging
from typing import Annotated

from fastapi import APIRouter, Depends
from pydantic import BaseModel, ConfigDict, Field, field_validator
from sqlalchemy import select
from sqlalchemy.exc import SQLAlchemyError
from sqlalchemy.orm import Session

from stock_manager.api.db import get_session
from stock_manager.api.errors import APIError
from stock_manager.api.models import Account
from stock_manager.api.pet_manager import InternalAccountsRoute
from stock_manager.api.schemas import StrictPositiveSQLInteger

router = APIRouter(route_class=InternalAccountsRoute)
logger = logging.getLogger(__name__)


class AccountIdsInput(BaseModel):
    model_config = ConfigDict(extra="forbid")

    account_ids: Annotated[list[StrictPositiveSQLInteger], Field(min_length=1, max_length=500)]

    @field_validator("account_ids")
    @classmethod
    def require_distinct_ids(cls, ids: list[int]) -> list[int]:
        if len(set(ids)) != len(ids):
            raise ValueError("Account ids must be distinct")
        return ids


class ExistingAccounts(BaseModel):
    existing: list[int]


@router.post("/exists", response_model=ExistingAccounts)
def check_accounts_exist(body: AccountIdsInput, db: Annotated[Session, Depends(get_session)]):
    try:
        ids = db.scalars(select(Account.id).where(Account.id.in_(body.account_ids)).order_by(Account.id)).all()
    except SQLAlchemyError as error:
        # A failed lookup must never be mistaken for deleted accounts.
        logger.error("Internal account lookup failed (%s)", type(error).__name__)
        raise APIError(500, "internal_error", "Internal Server Error") from None
    return ExistingAccounts(existing=list(ids))

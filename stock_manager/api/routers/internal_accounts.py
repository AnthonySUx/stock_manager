"""Authenticated account hints and household import."""

import hmac
from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException, Request, Response
from fastapi.routing import APIRoute
from fastapi.security.utils import get_authorization_scheme_param
from pydantic import BaseModel, ConfigDict
from sqlalchemy import select
from sqlalchemy.orm import Session, aliased

from stock_manager.api.account_service import PublicUUID
from stock_manager.api.db import get_session
from stock_manager.api.errors import APIError
from stock_manager.api.models import Account, HouseholdMember, Space

DB = Annotated[Session, Depends(get_session)]


class _PrivateRoute(APIRoute):
    key_field = ""

    def get_route_handler(self):
        handle = super().get_route_handler()

        async def authenticated(request: Request):
            keys = getattr(request.app.state.account_service.settings, self.key_field)
            if not keys:
                raise HTTPException(404, "Not Found")
            headers = request.headers.getlist("authorization")
            scheme, token = get_authorization_scheme_param(headers[0] if len(headers) == 1 else None)
            matched = False
            for key in keys:
                matched |= hmac.compare_digest(token.encode("latin-1"), key)
            if scheme.lower() != "bearer" or not matched:
                raise APIError(401, "service_key_invalid", "Invalid service key")
            return await handle(request)

        return authenticated


class NotificationRoute(_PrivateRoute):
    key_field = "notify_keys"


class HouseholdsRoute(_PrivateRoute):
    key_field = "pet_keys"


notifications = APIRouter(route_class=NotificationRoute)
households = APIRouter(route_class=HouseholdsRoute)


class SubjectInput(BaseModel):
    model_config = ConfigDict(extra="forbid")

    account_id: PublicUUID


@notifications.post("/account-changed", status_code=202, response_class=Response)
async def notify(body: SubjectInput, request: Request):
    request.app.state.account_sync.enqueue(str(body.account_id))


@households.post("/households/list")
def list_households(body: SubjectInput, db: DB):
    own_membership = aliased(HouseholdMember)
    owner = aliased(Account)
    own_spaces = (
        select(own_membership.space_id).join(owner, own_membership.account_id == owner.id)
        .where(owner.subject == str(body.account_id), owner.state == "active", own_membership.archived_at.is_(None))
    )
    rows = db.execute(
        select(Space.id, Space.name, Account.subject, HouseholdMember.name, HouseholdMember.color)
        .join(HouseholdMember, HouseholdMember.space_id == Space.id)
        .join(Account, Account.id == HouseholdMember.account_id)
        .where(
            Space.kind == "shared", Space.id.in_(own_spaces),
            HouseholdMember.archived_at.is_(None), Account.state == "active",
        )
        .order_by(Space.id, HouseholdMember.position, HouseholdMember.id)
    )
    result = {}
    for space_id, space_name, subject, name, color in rows:
        household = result.setdefault(space_id, {"id": space_id, "name": space_name, "members": []})
        household["members"].append({"account_id": subject, "name": name, "color": color})
    return {"households": list(result.values())}

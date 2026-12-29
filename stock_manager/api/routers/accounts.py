"""Local account and device session endpoints."""

from datetime import datetime, timezone
from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, Depends, Header, HTTPException, Path, Request
from pydantic import BaseModel, ConfigDict, StringConstraints, model_validator
from sqlalchemy import select
from sqlalchemy.orm import Session
from starlette.concurrency import run_in_threadpool

from stock_manager.api import account_services as service
from stock_manager.api.account_service import Code, InvalidGrant, Locale, Name, PublicUUID, Unavailable, unavailable
from stock_manager.api.auth import AuthContext, SESSION_LIFETIME, require_auth
from stock_manager.api.db import get_session
from stock_manager.api.models import Account, AccountSession
from stock_manager.api.schemas import SQL_INTEGER_MAX

auth_router = APIRouter()
account_router = APIRouter()
DB = Annotated[Session, Depends(get_session)]
CurrentAuth = Annotated[AuthContext, Depends(require_auth)]


class LoginInput(BaseModel):
    model_config = ConfigDict(extra="forbid")

    code: Code
    verifier: Code
    device_name: Annotated[str, StringConstraints(min_length=1, max_length=100)]


class AccountPatch(BaseModel):
    model_config = ConfigDict(extra="forbid")

    display_name: Name | None = None
    ui_locale: Locale | None = None

    @model_validator(mode="after")
    def require_update(self):
        if not self.model_fields_set or any(getattr(self, key) is None for key in self.model_fields_set):
            raise ValueError("At least one account field is required")
        return self


class AccountResponse(BaseModel):
    id: int
    account_id: UUID
    display_name: Name
    ui_locale: Locale

    @classmethod
    def from_row(cls, row: Account):
        return cls(id=row.id, account_id=row.subject, display_name=row.display_name, ui_locale=row.ui_locale)


class SessionResponse(BaseModel):
    token: str
    account: AccountResponse


class DeviceResponse(BaseModel):
    id: int
    device_name: str
    created_at: datetime
    last_used_at: datetime
    current: bool


@auth_router.get("/config")
def config(request: Request):
    settings = request.app.state.account_service.settings
    if settings.url is None:
        raise HTTPException(404, "Not Found")
    return {"account_service_url": settings.url, "service_id": settings.service_id}


def _persist_login(request: Request, body: LoginInput, identity):
    # These sessions start after redemption and close before notifying the sync worker.
    with request.app.state.account_sessions() as db:
        account, token, created = service.login(db, identity, body.device_name, request.app.state.account_now())
        response = SessionResponse(token=token, account=AccountResponse.from_row(account))
        db.commit()
    return response, created


@auth_router.post("/session", response_model=SessionResponse, status_code=201)
async def login(body: LoginInput, request: Request):
    try:
        identity = await request.app.state.account_service.login(body.code, body.verifier)
    except InvalidGrant:
        raise service.login_code_invalid() from None
    except Unavailable:
        raise unavailable() from None
    response, created = await run_in_threadpool(_persist_login, request, body, identity)
    if created:
        request.app.state.account_sync.enqueue(str(identity.account_id))
    return response


@auth_router.delete("/session", status_code=204)
def logout(auth: CurrentAuth, db: DB):
    account, session_id = service.lock_current_account(db, auth)
    db.delete(db.get(AccountSession, session_id))
    service.record_account(db, account, "logout")
    db.commit()


@auth_router.get("/sessions", response_model=list[DeviceResponse])
def list_sessions(auth: CurrentAuth, db: DB):
    current = auth.session.id
    rows = db.scalars(select(AccountSession).where(
        AccountSession.account_id == auth.account.id,
        AccountSession.session_version >= auth.account.session_version,
        AccountSession.last_used_at > auth.now() - SESSION_LIFETIME,
    ).order_by(AccountSession.id))
    return [
        DeviceResponse(
            id=row.id, device_name=row.device_name, current=row.id == current,
            created_at=row.created_at.replace(tzinfo=timezone.utc),
            last_used_at=row.last_used_at.replace(tzinfo=timezone.utc),
        )
        for row in rows
    ]


@auth_router.delete("/sessions/{session_id}", status_code=204)
def revoke_session(session_id: Annotated[int, Path(ge=1, le=SQL_INTEGER_MAX)], auth: CurrentAuth, db: DB):
    account, _ = service.lock_current_account(db, auth)
    target = db.get(AccountSession, session_id)
    if target is not None and target.account_id == account.id:
        db.delete(target)
        service.record_account(db, account, "session_revoke")
    db.commit()


@auth_router.post("/sessions/revoke-others", status_code=204)
def revoke_others(auth: CurrentAuth, db: DB):
    account, session_id = service.lock_current_account(db, auth)
    service.revoke_sessions(db, account.id, keep=session_id)
    service.record_account(db, account, "sessions_revoke")
    db.commit()


@account_router.get("", response_model=AccountResponse)
def get_account(auth: CurrentAuth):
    return AccountResponse.from_row(auth.account)


@account_router.patch("", response_model=AccountResponse)
def patch_account(body: AccountPatch, auth: CurrentAuth, db: DB, _key: Annotated[PublicUUID, Header(alias="Idempotency-Key")]):
    account, _ = service.lock_current_account(db, auth)
    changed = False
    for field, value in body.model_dump(exclude_unset=True).items():
        if getattr(account, field) != value:
            setattr(account, field, value)
            changed = True
    if changed:
        service.record_account(db, account, "update")
    response = AccountResponse.from_row(account)
    db.commit()
    return response

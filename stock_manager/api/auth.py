"""Unified bearer authentication for account and legacy business routes."""

import os
import secrets
from collections.abc import Callable
from dataclasses import dataclass, field, replace
from datetime import datetime, timedelta
from hashlib import sha256
from typing import Annotated, Literal

from fastapi import Depends, HTTPException, Request
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy import select
from sqlalchemy.orm import Session
from starlette.routing import get_route_path

from stock_manager.api.db import get_session
from stock_manager.api.errors import APIError
from stock_manager.api.models import Account, AccountSession, HouseholdMember, utcnow

_bearer = HTTPBearer(auto_error=False, description="Device session or legacy household API token")
KEY_BYTES = 32
SESSION_LIFETIME = timedelta(days=30)
SESSION_REFRESH = timedelta(hours=1)


@dataclass(frozen=True)
class AuthContext:
    kind: Literal["legacy", "session"]
    account: Account | None = field(default=None, repr=False)
    session: AccountSession | None = field(default=None, repr=False)
    legacy_token: str | None = field(default=None, repr=False)
    space_id: int | None = None
    member: HouseholdMember | None = field(default=None, repr=False)
    now: Callable[[], datetime] = field(default=utcnow, repr=False)

    @property
    def quota_key(self) -> str | int | None:
        return self.account.id if self.kind == "session" else self.legacy_token


def auth_disabled() -> bool:
    return os.getenv("API_AUTH_DISABLED", "false").strip().lower() == "true"


def configured_token() -> str:
    return os.getenv("API_TOKEN", "").strip()


def legacy_enabled() -> bool:
    return os.getenv("LEGACY_API_TOKEN_ENABLED", "true").strip().lower() == "true"


def auth_secret() -> bytes:
    value = os.getenv("AUTH_SECRET", "").strip()
    if not value:
        raise RuntimeError(
            "AUTH_SECRET is required. Generate one with "
            "python3 -c \"import secrets; print(secrets.token_urlsafe(32))\" and put it in .env."
        )
    return value.encode("utf-8")


def check_auth_config() -> None:
    auth_secret()
    if legacy_enabled() and not auth_disabled() and not configured_token():
        raise RuntimeError(
            "API_TOKEN is not set. Generate one with "
            "python3 -c \"import secrets; print(secrets.token_urlsafe(32))\" and put it in .env, "
            "or set API_AUTH_DISABLED=true for local development only."
        )


def account_route(path: str) -> bool:
    return (
        path.startswith("/api/auth/") or path in {"/api/account", "/api/spaces"}
        or path.startswith(("/api/account/", "/api/spaces/"))
    )


def token_digest(token: str) -> str:
    return sha256(token.encode("ascii")).hexdigest()


def invalid_session() -> APIError:
    return APIError(401, "session_invalid", "Missing, invalid or expired session")


def valid_session(account: Account | None, session: AccountSession | None, now: datetime) -> bool:
    return (
        account is not None and session is not None and account.state == "active"
        and session.account_id == account.id and session.session_version >= account.session_version
        and session.last_used_at > now - SESSION_LIFETIME
    )


def _legacy_context(request: Request, db: Session, token: str | None = None) -> AuthContext:
    space_id = request.app.state.legacy_space_id
    if space_id is None:
        raise APIError(404, "space_not_found", "Space not found")
    db.info["space_id"] = space_id
    return AuthContext("legacy", legacy_token=token, space_id=space_id)


def _in_space(request: Request, db: Session, auth: AuthContext) -> AuthContext:
    header = request.headers.get("X-Space-Id")
    if header is None:
        raise APIError(422, "space_required", "X-Space-Id is required")
    value = header.lstrip("0")
    if not value.isascii() or not value.isdecimal() or len(value) > 10 or int(value) > 2**31 - 1:
        raise APIError(404, "space_not_found", "Space not found")
    space_id = int(value)
    member = db.scalar(select(HouseholdMember).where(
        HouseholdMember.space_id == space_id, HouseholdMember.account_id == auth.account.id,
        HouseholdMember.archived_at.is_(None),
    ))
    if member is None:
        raise APIError(404, "space_not_found", "Space not found")
    db.info["space_id"] = space_id
    db.info["session_account_id"] = auth.account.id
    return replace(auth, space_id=space_id, member=member)


def require_auth(
    request: Request,
    db: Annotated[Session, Depends(get_session)],
    credentials: Annotated[HTTPAuthorizationCredentials | None, Depends(_bearer)],
) -> AuthContext:
    account_only = account_route(get_route_path(request.scope))
    provided = credentials.credentials if credentials else ""
    expected = configured_token()
    if not account_only and auth_disabled() and not provided:
        return _legacy_context(request, db)
    if legacy_enabled() and expected and secrets.compare_digest(provided.encode(), expected.encode()):
        if account_only:
            raise invalid_session()
        return _legacy_context(request, db, None if auth_disabled() else provided)

    if len(provided) == 43 and provided.isascii() and all(c.isalnum() or c in "-_" for c in provided):
        row = db.execute(
            select(Account, AccountSession)
            .join(AccountSession, Account.id == AccountSession.account_id)
            .where(AccountSession.token_hash == token_digest(provided))
        ).one_or_none()
        if row is not None:
            account, session = row
            clock = getattr(request.app.state, "account_now", None) or utcnow
            now = clock()
            if not valid_session(account, session, now):
                raise invalid_session()
            auth = AuthContext("session", account, session, now=clock)
            if session.last_used_at <= now - SESSION_REFRESH:
                from stock_manager.api.account_services import lock_current_account

                account, session_id = lock_current_account(db, auth)
                session = db.get(AccountSession, session_id)
                if session.last_used_at <= now - SESSION_REFRESH:
                    session.last_used_at = now
                db.flush()
                db.expunge(account)
                db.expunge(session)
                db.commit()
                auth = replace(auth, account=account, session=session)
            return auth if account_only else _in_space(request, db, auth)
        if not auth_disabled():
            raise invalid_session()

    if account_only:
        raise invalid_session()
    if auth_disabled():
        return _legacy_context(request, db)
    raise HTTPException(401, "Missing or invalid API token", headers={"WWW-Authenticate": "Bearer"})

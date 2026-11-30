"""Unified bearer authentication for account and legacy business routes."""

import os
import secrets
from dataclasses import dataclass, field
from datetime import timedelta
from hashlib import sha256
from typing import Annotated, Literal

from fastapi import Depends, HTTPException, Request
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy import select, update
from sqlalchemy.orm import Session

from stock_manager.api.auth_kdf import DEFAULT_CLIENT_ITERATIONS, KEY_BYTES, decode_base64url
from stock_manager.api.db import get_session
from stock_manager.api.errors import APIError
from stock_manager.api.models import Account, AccountSession, utcnow

_bearer = HTTPBearer(auto_error=False, description="Device session or legacy household API token")
SESSION_LIFETIME = timedelta(days=90)
SESSION_REFRESH = timedelta(hours=1)


@dataclass(frozen=True)
class AuthContext:
    kind: Literal["legacy", "session"]
    account: Account | None = field(default=None, repr=False)
    session: AccountSession | None = field(default=None, repr=False)
    legacy_token: str | None = field(default=None, repr=False)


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


def client_iterations() -> int:
    try:
        count = int(os.getenv("AUTH_CLIENT_ITERATIONS", str(DEFAULT_CLIENT_ITERATIONS)))
        if 0 < count <= 2**31 - 1:
            return count
    except ValueError:
        pass
    raise RuntimeError("AUTH_CLIENT_ITERATIONS must be a positive 32-bit integer")


def check_auth_config() -> None:
    auth_secret()
    client_iterations()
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


def require_auth(
    request: Request,
    db: Annotated[Session, Depends(get_session)],
    credentials: Annotated[HTTPAuthorizationCredentials | None, Depends(_bearer)],
) -> AuthContext:
    account_only = account_route(request.url.path)
    provided = credentials.credentials if credentials else ""
    expected = configured_token()
    if not account_only and auth_disabled() and not provided:
        return AuthContext("legacy")
    if legacy_enabled() and expected and secrets.compare_digest(provided.encode(), expected.encode()):
        if account_only:
            raise invalid_session()
        return AuthContext("legacy", legacy_token=None if auth_disabled() else provided)

    # Only query the database for credentials with the shape of a session token.
    try:
        decode_base64url(provided, KEY_BYTES)
    except ValueError:
        pass
    else:
        row = db.execute(
            select(Account, AccountSession)
            .join(AccountSession, Account.id == AccountSession.account_id)
            .where(AccountSession.token_hash == token_digest(provided))
        ).one_or_none()
        if row is not None:
            account, session = row
            now = utcnow()
            if session.last_used_at <= now - SESSION_LIFETIME:
                raise invalid_session()
            if not account_only:
                raise APIError(401, "session_scope_unavailable", "Sessions cannot access business routes")
            refresh_before = now - SESSION_REFRESH
            if session.last_used_at <= refresh_before:
                db.execute(
                    update(AccountSession)
                    .where(AccountSession.id == session.id, AccountSession.last_used_at <= refresh_before)
                    .values(last_used_at=now)
                )
                # Keep verified data available after closing the refresh transaction.
                db.expunge(account)
                db.expunge(session)
                db.commit()
            return AuthContext("session", account, session)

    if account_only:
        raise invalid_session()
    if auth_disabled():
        return AuthContext("legacy")
    raise HTTPException(401, "Missing or invalid API token", headers={"WWW-Authenticate": "Bearer"})

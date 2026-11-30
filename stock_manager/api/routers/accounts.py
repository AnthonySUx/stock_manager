"""Personal account and device session endpoints."""

import hmac
import os
from ipaddress import ip_address
from typing import Annotated, Literal

from fastapi import APIRouter, Depends, Request
from pydantic import AfterValidator, BaseModel, ConfigDict, StringConstraints
from sqlalchemy import delete, select
from sqlalchemy.orm import Session

from stock_manager.api import account_services as service
from stock_manager.api.auth import AuthContext, auth_secret, client_iterations, require_auth
from stock_manager.api.auth_kdf import SALT_BYTES, encode_base64url
from stock_manager.api.db import get_session
from stock_manager.api.models import Account, AccountSession

auth_router = APIRouter()
account_router = APIRouter()
DB = Annotated[Session, Depends(get_session)]
CurrentAuth = Annotated[AuthContext, Depends(require_auth)]
Name = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=100)]
_EMAIL_ATOM = r"[A-Za-z0-9!#$%&'*+/=?^_\x60{|}~-]+"
_DOMAIN_LABEL = r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?"


def _check_local_part(value: str) -> str:
    if len(value.partition("@")[0]) > 64:
        raise ValueError("Invalid email address")
    return value


Email = Annotated[
    str,
    StringConstraints(
        strip_whitespace=True, to_lower=True, max_length=254,
        pattern=rf"^{_EMAIL_ATOM}(?:\.{_EMAIL_ATOM})*@{_DOMAIN_LABEL}(?:\.{_DOMAIN_LABEL})+$",
    ),
    AfterValidator(_check_local_part),
]
Locale = Literal["zh-CN", "en"]


class EmailInput(BaseModel):
    email: Email


class LoginInput(EmailInput):
    auth_key: str
    device_name: Name


class RegisterInput(LoginInput):
    display_name: Name
    salt: str


class AuthKeyInput(BaseModel):
    auth_key: str


class PasswordInput(AuthKeyInput):
    current_auth_key: str
    salt: str


class AccountPatch(BaseModel):
    display_name: Name | None = None
    ui_locale: Locale | None = None


class AccountResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: int
    display_name: str
    ui_locale: Locale


class SessionResponse(BaseModel):
    token: str


class PreloginResponse(BaseModel):
    salt: str
    iterations: int


def client_ip(request: Request) -> str:
    header = os.getenv("TRUSTED_PROXY_IP_HEADER", "").strip()
    if header:
        address = request.headers.get(header, "").partition(",")[0].strip()
        try:
            # Zone IDs are local interface names and do not identify a remote client.
            if "%" not in address:
                return str(ip_address(address))
        except ValueError:
            pass
    return request.client.host if request.client else ""


@auth_router.post("/prelogin", response_model=PreloginResponse)
def prelogin(body: EmailInput, db: DB):
    account = db.scalar(select(Account).where(Account.email == body.email))
    if account is not None:
        return PreloginResponse(salt=account.client_salt, iterations=account.client_iterations)
    salt = hmac.digest(auth_secret(), f"prelogin:{body.email}".encode(), "sha256")[:SALT_BYTES]
    return PreloginResponse(salt=encode_base64url(salt), iterations=client_iterations())


@auth_router.post("/register", response_model=SessionResponse, status_code=201)
def register(body: RegisterInput, db: DB):
    account = Account(
        email=body.email, display_name=body.display_name, ui_locale="zh-CN", client_iterations=client_iterations(),
    )
    service.set_credential(account, body.salt, body.auth_key)
    db.add(account)
    service.flush_unique_email(db)
    token = service.new_session(db, account, body.device_name)
    service.record_account(db, account, "register")
    db.commit()
    return SessionResponse(token=token)


@auth_router.post("/login", response_model=SessionResponse)
def login(body: LoginInput, request: Request, db: DB):
    key = service.parse_key(body.auth_key)
    with request.app.state.account_limits.login_attempt(body.email, client_ip(request)):
        account = service.authenticate(db, body.email, key)
        token = service.new_session(db, account, body.device_name)
        service.record_account(db, account, "login")
        db.commit()
    return SessionResponse(token=token)


@auth_router.post("/logout", status_code=204)
def logout(auth: CurrentAuth, db: DB):
    account, session_id = service.lock_current_account(db, auth)
    db.execute(delete(AccountSession).where(AccountSession.id == session_id))
    service.record_account(db, account, "logout")
    db.commit()


@account_router.get("", response_model=AccountResponse)
def get_account(auth: CurrentAuth):
    return auth.account


@account_router.patch("", response_model=AccountResponse)
def patch_account(body: AccountPatch, auth: CurrentAuth, db: DB):
    account, _ = service.lock_current_account(db, auth)
    for field, value in body.model_dump(exclude_none=True).items():
        setattr(account, field, value)
    service.record_account(db, account, "update")
    response = AccountResponse.model_validate(account)
    db.commit()
    return response


@account_router.post("/password", status_code=204)
def change_password(body: PasswordInput, auth: CurrentAuth, request: Request, db: DB):
    account, session_id = service.lock_current_account(db, auth)
    service.confirm_key(account, body.current_auth_key, request.app.state.account_limits)
    service.set_credential(account, body.salt, body.auth_key)
    service.revoke_sessions(db, account.id, keep=session_id)
    service.record_account(db, account, "password_change")
    db.commit()


@account_router.post("/sessions/revoke-others", status_code=204)
def revoke_others(body: AuthKeyInput, auth: CurrentAuth, request: Request, db: DB):
    account, session_id = service.lock_current_account(db, auth)
    service.confirm_key(account, body.auth_key, request.app.state.account_limits)
    service.revoke_sessions(db, account.id, keep=session_id)
    service.record_account(db, account, "sessions_revoke")
    db.commit()


@account_router.delete("", status_code=204)
def delete_account(body: AuthKeyInput, auth: CurrentAuth, request: Request, db: DB):
    account, _ = service.lock_current_account(db, auth)
    service.confirm_key(account, body.auth_key, request.app.state.account_limits)
    service.revoke_sessions(db, account.id)
    service.record_account(db, account, "delete")
    db.delete(account)
    db.commit()

"""Personal account and device session endpoints."""

import hmac
import os
from datetime import datetime, timedelta, timezone
from ipaddress import ip_address
from typing import Annotated, Literal

import jwt
from fastapi import APIRouter, BackgroundTasks, Depends, Request, Response
from pydantic import AfterValidator, BaseModel, ConfigDict, Field, StringConstraints
from sqlalchemy import delete, select
from sqlalchemy.orm import Session

from stock_manager.api import account_email as codes
from stock_manager.api import account_services as service
from stock_manager.api import media, space_services
from stock_manager.api.auth import AuthContext, auth_secret, client_iterations, require_auth
from stock_manager.api.auth_kdf import SALT_BYTES, encode_base64url
from stock_manager.api.db import get_session
from stock_manager.api.email_delivery import AccountEmail, deliver
from stock_manager.api.localization import normalize_locale
from stock_manager.api.members import MEMBER_NAME_MAX_LENGTH
from stock_manager.api.models import Account, AccountSession, ActivityLog, EmailCode, Space, utcnow
from stock_manager.api.pet_manager import ConfirmationRoute
from stock_manager.api.schemas import StrictPositiveSQLInteger

auth_router = APIRouter()
account_router = APIRouter()
confirmation_router = APIRouter(route_class=ConfirmationRoute)
DB = Annotated[Session, Depends(get_session)]
CurrentAuth = Annotated[AuthContext, Depends(require_auth)]
DeviceName = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=100)]
DisplayName = Annotated[
    str, StringConstraints(strip_whitespace=True, min_length=1, max_length=MEMBER_NAME_MAX_LENGTH),
]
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
    device_name: DeviceName


class RegisterInput(LoginInput):
    display_name: DisplayName
    salt: str
    email_code: str | None = None


class EmailCodeRequest(EmailInput):
    purpose: Literal["register", "reset"]


class CodeInput(BaseModel):
    email_code: str


class ResetInput(EmailInput, CodeInput):
    auth_key: str
    salt: str
    device_name: DeviceName = "Password reset"


class EmailChangeInput(EmailInput):
    auth_key: str


class AuthKeyInput(BaseModel):
    auth_key: str


class ConfirmationInput(AuthKeyInput):
    model_config = ConfigDict(extra="forbid")

    auth_key: str = Field(repr=False)
    action: Literal["pet_manager.remove_member"]
    space_id: StrictPositiveSQLInteger
    member_id: StrictPositiveSQLInteger


class ConfirmationResponse(BaseModel):
    confirmation: str = Field(repr=False)
    expires_at: datetime


class PasswordInput(AuthKeyInput):
    current_auth_key: str
    salt: str


class AccountPatch(BaseModel):
    display_name: DisplayName | None = None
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
def register(body: RegisterInput, request: Request, db: DB):
    if request.app.state.email_delivery.mode != "disabled":
        row = codes.current_code(db, "register", email=body.email)
        codes.verify_code(
            db, request.app.state.account_limits, client_ip(request), body.email_code, row,
            subject=body.email, account_id=None,
        )
    account = Account(
        email=body.email, display_name=body.display_name, ui_locale="zh-CN", client_iterations=client_iterations(),
        email_verified_at=utcnow(),
    )
    service.set_credential(account, body.salt, body.auth_key)
    db.add(account)
    service.flush_unique_email(db)
    space_services.create_space(db, account, account.display_name, kind="personal")
    token = service.new_session(db, account, body.device_name)
    service.record_account(db, account, "register")
    db.commit()
    return SessionResponse(token=token)


@auth_router.post("/login", response_model=SessionResponse)
def login(body: LoginInput, request: Request, background: BackgroundTasks, db: DB):
    key = service.parse_key(body.auth_key)
    with request.app.state.account_limits.login_attempt(body.email, client_ip(request)):
        account = service.authenticate(db, body.email, key)
        notice = AccountEmail("new_device", account.email, account.ui_locale)
        token = service.new_session(db, account, body.device_name)
        service.record_account(db, account, "login")
        db.commit()
    queue_email(request, background, notice)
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
def change_password(body: PasswordInput, auth: CurrentAuth, request: Request, background: BackgroundTasks, db: DB):
    account, session_id = service.lock_current_account(db, auth)
    service.confirm_key(account, body.current_auth_key, request.app.state.account_limits)
    service.set_credential(account, body.salt, body.auth_key)
    service.revoke_sessions(db, account.id, keep=session_id)
    service.record_account(db, account, "password_change")
    notice = AccountEmail("password_changed", account.email, account.ui_locale)
    db.commit()
    queue_email(request, background, notice)


@confirmation_router.post("/confirmations", response_model=ConfirmationResponse, status_code=201)
def create_confirmation(body: ConfirmationInput, auth: CurrentAuth, request: Request, response: Response, db: DB):
    account, _ = service.lock_current_account(db, auth)
    service.confirm_key(account, body.auth_key, request.app.state.account_limits)
    issued_at = utcnow().replace(tzinfo=timezone.utc, microsecond=0)
    expires_at = issued_at + timedelta(seconds=300)
    confirmation = jwt.encode({
        "iss": "stock_manager",
        "aud": "pet_manager",
        "sub": str(account.id),
        "action": body.action,
        "space_id": body.space_id,
        "member_id": body.member_id,
        "iat": int(issued_at.timestamp()),
        "exp": int(expires_at.timestamp()),
    }, request.app.state.pet_manager_confirmation_key, algorithm="HS256")
    db.commit()
    response.headers["Cache-Control"] = "no-store"
    return ConfirmationResponse(confirmation=confirmation, expires_at=expires_at)


@account_router.post("/sessions/revoke-others", status_code=204)
def revoke_others(body: AuthKeyInput, auth: CurrentAuth, request: Request, db: DB):
    account, session_id = service.lock_current_account(db, auth)
    service.confirm_key(account, body.auth_key, request.app.state.account_limits)
    service.revoke_sessions(db, account.id, keep=session_id)
    service.record_account(db, account, "sessions_revoke")
    db.commit()


@account_router.delete("", status_code=204)
@media.file_transaction()
def delete_account(body: AuthKeyInput, auth: CurrentAuth, request: Request, db: DB):
    account, _ = service.lock_current_account(db, auth)
    service.confirm_key(account, body.auth_key, request.app.state.account_limits)
    hashes = space_services.remove_account_spaces(db, account)
    service.revoke_sessions(db, account.id)
    db.execute(delete(EmailCode).where(EmailCode.account_id == account.id))
    db.execute(delete(ActivityLog).where(
        ActivityLog.space_id.is_(None), ActivityLog.entity_type == "account", ActivityLog.entity_id == str(account.id),
    ))
    service.record_account(db, account, "delete")
    db.delete(account)
    db.commit()
    legacy_space_id = request.app.state.legacy_space_id
    if legacy_space_id is not None and db.get(Space, legacy_space_id) is None:
        request.app.state.legacy_space_id = None
    for digest in hashes:
        media.delete_files_if_unused(db, digest)



def queue_email(request: Request, background: BackgroundTasks, email: AccountEmail) -> None:
    delivery = request.app.state.email_delivery
    if delivery.mode != "disabled":
        background.add_task(deliver, delivery, email)


@auth_router.post("/email-code", status_code=202, response_class=Response)
def request_email_code(body: EmailCodeRequest, request: Request, background: BackgroundTasks, db: DB):
    if request.app.state.email_delivery.mode == "disabled":
        return
    codes.limit_send(request.app.state.account_limits, body.email, client_ip(request))
    account_id = db.scalar(select(Account.id).where(Account.email == body.email))
    account = None
    if account_id is not None:
        # Acquire account locks before code locks, as in password reset.
        account = service.lock_account(db, Account.id == account_id)
        if account is not None and account.email != body.email:
            account = None
    locale = account.ui_locale if account is not None else normalize_locale(request.headers.get("Accept-Language"))
    account_id = account.id if account is not None else None
    # Issue a row for either account state so attempts and expiry have the same shape.
    code = codes.issue_code(db, body.email, body.purpose, account_id)
    db.commit()
    if body.purpose == "register" and account_id is not None:
        queue_email(request, background, AccountEmail("register_existing", body.email, locale or "zh-CN"))
    elif body.purpose == "register" or account_id is not None:
        queue_email(request, background, AccountEmail(body.purpose, body.email, locale or "zh-CN", code))


@auth_router.post("/reset-password", response_model=SessionResponse)
def reset_password(body: ResetInput, request: Request, background: BackgroundTasks, db: DB):
    enabled = request.app.state.email_delivery.mode != "disabled"
    account = service.lock_account(db, Account.email == body.email) if enabled else None
    row = codes.current_code(db, "reset", email=body.email) if enabled else None
    codes.verify_code(
        db, request.app.state.account_limits, client_ip(request), body.email_code, row,
        subject=body.email, account_id=account.id if account is not None else None, account_required=True,
    )
    service.set_credential(account, body.salt, body.auth_key)
    account.email_verified_at = utcnow()
    service.revoke_sessions(db, account.id)
    token = service.new_session(db, account, body.device_name)
    service.record_account(db, account, "password_reset")
    notice = AccountEmail("password_reset", account.email, account.ui_locale)
    db.commit()
    queue_email(request, background, notice)
    return SessionResponse(token=token)


@account_router.post("/email", status_code=202, response_class=Response)
def request_email_change(
    body: EmailChangeInput, auth: CurrentAuth, request: Request, background: BackgroundTasks, db: DB,
):
    account, _ = service.lock_current_account(db, auth)
    service.confirm_key(account, body.auth_key, request.app.state.account_limits)
    if request.app.state.email_delivery.mode == "disabled":
        db.rollback()
        return
    codes.limit_send(request.app.state.account_limits, body.email, client_ip(request))
    code = codes.issue_code(db, body.email, "change_email", account.id)
    email = AccountEmail("change_email", body.email, account.ui_locale, code)
    db.commit()
    queue_email(request, background, email)


@account_router.post("/email/confirm", status_code=204)
def confirm_email_change(
    body: CodeInput, auth: CurrentAuth, request: Request, background: BackgroundTasks, db: DB,
):
    account, _ = service.lock_current_account(db, auth)
    enabled = request.app.state.email_delivery.mode != "disabled"
    row = codes.current_code(db, "change_email", account_id=account.id) if enabled else None
    verified = codes.verify_code(
        db, request.app.state.account_limits, client_ip(request), body.email_code, row,
        subject=row.email if row is not None else account.email, account_id=account.id,
    )
    old_email = account.email
    new_email = verified.email
    account.email = new_email
    account.email_verified_at = utcnow()
    service.flush_unique_email(db)
    service.record_account(db, account, "email_change")
    notice = AccountEmail("email_changed", old_email, account.ui_locale)
    db.commit()
    if old_email != new_email:
        queue_email(request, background, notice)

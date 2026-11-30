"""Issue, verify and consume one-time email codes within account transactions."""

import hmac
import re
import secrets
from datetime import timedelta
from math import ceil
from uuid import uuid4

from sqlalchemy import select, update
from sqlalchemy.orm import Session

from stock_manager.api.auth import auth_secret
from stock_manager.api.errors import APIError
from stock_manager.api.models import EmailCode, utcnow

CODE_LIFETIME = timedelta(minutes=10)
MAX_ATTEMPTS = 5


def _code_hash(code_id: str, code: str) -> str:
    return hmac.digest(auth_secret(), (code_id + code).encode("ascii"), "sha256").hex()


def issue_code(db: Session, email: str, purpose: str, account_id: int | None = None) -> str:
    now = utcnow()
    superseded = EmailCode.email == email
    if purpose == "change_email":
        # Confirmation contains only the code, so keep one pending address per account.
        superseded = superseded | (EmailCode.account_id == account_id)
    db.execute(update(EmailCode).where(
        EmailCode.purpose == purpose, EmailCode.used_at.is_(None), superseded,
    ).values(used_at=now))
    code_id = str(uuid4())
    code = f"{secrets.randbelow(1_000_000):06d}"
    db.add(EmailCode(
        id=code_id, email=email, purpose=purpose, account_id=account_id, code_hash=_code_hash(code_id, code),
        expires_at=now + CODE_LIFETIME,
    ))
    return code


def limit_send(limits, email: str, ip: str) -> None:
    limits.charge(
        ("email_send", email, 60, 1), ("email_send", email, 3600, 5),
        ("email_send_ip", ip, 3600, 20), code="email_code_locked",
    )


def _invalid_code() -> APIError:
    return APIError(422, "email_code_invalid", "Invalid, used or expired email verification code")


def current_code(db: Session, purpose: str, *, email: str | None = None, account_id: int | None = None):
    target = EmailCode.email == email if email is not None else EmailCode.account_id == account_id
    criteria = (EmailCode.purpose == purpose, EmailCode.used_at.is_(None), target)
    if db.get_bind().dialect.name == "sqlite":
        # Serialize consumption and replacement on SQLite, where FOR UPDATE is unavailable.
        db.execute(update(EmailCode).where(*criteria).values(attempts=EmailCode.attempts))
    return db.scalar(select(EmailCode).where(*criteria).with_for_update().execution_options(populate_existing=True))


def verify_code(
    db: Session, limits, ip: str, code: str | None, row: EmailCode | None,
    *, subject: str, account_id: int | None, account_required: bool = False,
) -> EmailCode:
    limits.charge(
        ("email_check", subject, 600, 10), ("email_check_ip", ip, 600, 60), code="email_code_locked",
    )
    now = utcnow()
    if row is None or row.expires_at <= now:
        raise _invalid_code()
    if row.attempts >= MAX_ATTEMPTS:
        raise APIError(
            429, "email_code_locked", "Too many verification attempts",
            retry_after=ceil((row.expires_at - now).total_seconds()),
        )
    valid = code is not None and re.fullmatch(r"[0-9]{6}", code) and hmac.compare_digest(
        row.code_hash, _code_hash(row.id, code),
    )
    if not valid or row.account_id != account_id or (account_required and account_id is None):
        row.attempts += 1
        db.commit()
        raise _invalid_code()
    row.used_at = now
    return row

"""Persist local accounts and manage their sessions."""

import secrets

from sqlalchemy import inspect, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from stock_manager.api import activity
from stock_manager.api.auth import AuthContext, KEY_BYTES, invalid_session, token_digest, valid_session
from stock_manager.api.db import begin_account_write
from stock_manager.api.errors import APIError
from stock_manager.api.models import Account, AccountSession, DeletedSubject


def login_code_invalid() -> APIError:
    return APIError(401, "login_code_invalid", "Invalid login code")


def lock_account(db: Session, account_id: int) -> Account | None:
    return db.get(Account, account_id, with_for_update=True, populate_existing=True)


def lock_current_account(
    db: Session, auth: AuthContext, *, observed_version: int | None = None,
) -> tuple[Account, int]:
    account_id = inspect(auth.account).identity[0]
    session_id = inspect(auth.session).identity[0]
    # Restart the dependency's read transaction before taking account locks.
    db.rollback()
    begin_account_write(db)
    account = lock_account(db, account_id)
    session = db.get(AccountSession, session_id, with_for_update=True, populate_existing=True)
    if account is not None and account.state == "active" and observed_version is not None:
        account.session_version = max(account.session_version, observed_version)
        if not valid_session(account, session, auth.now()):
            db.commit()
            raise invalid_session()
    if not valid_session(account, session, auth.now()):
        raise invalid_session()
    return account, session_id


def _duplicate_subject(exc: IntegrityError) -> bool:
    original = exc.orig
    return (
        getattr(original, "sqlite_errorname", "") == "SQLITE_CONSTRAINT_UNIQUE"
        and "accounts.subject" in str(original)
    ) or (
        original.args[:1] == (1062,) and "subject" in str(original).rsplit("for key", 1)[-1]
    )


def login(db: Session, identity, device_name: str, now):
    from stock_manager.api.space_services import create_space

    subject = str(identity.account_id)
    begin_account_write(db)
    account_id = db.scalar(select(Account.id).where(Account.subject == subject))
    created = False
    if account_id is None:
        if db.get(DeletedSubject, subject) is not None:
            raise login_code_invalid()
        account = Account(
            subject=subject, display_name=identity.display_name, ui_locale=identity.locale,
            session_version=identity.session_version, created_at=now,
        )
        try:
            with db.begin_nested():
                db.add(account)
                db.flush()
        except IntegrityError as exc:
            if not _duplicate_subject(exc):
                raise
            account_id = db.scalar(select(Account.id).where(Account.subject == subject))
        else:
            created = True
            account_id = account.id

    account = lock_account(db, account_id) if account_id is not None else None
    if (
        account is None or account.state != "active" or account.session_version > identity.session_version
        or db.get(DeletedSubject, subject) is not None
    ):
        raise login_code_invalid()
    if created:
        create_space(db, account, account.display_name, kind="personal")
    account.session_version = identity.session_version
    token = secrets.token_urlsafe(KEY_BYTES)
    db.add(AccountSession(
        account_id=account.id, token_hash=token_digest(token), device_name=device_name,
        session_version=identity.session_version, created_at=now, last_used_at=now,
    ))
    record_account(db, account, "register" if created else "login")
    return account, token, created


def revoke_sessions(db: Session, account_id: int, *, keep: int | None = None) -> None:
    query = select(AccountSession.id).where(AccountSession.account_id == account_id).order_by(AccountSession.id)
    if keep is not None:
        query = query.where(AccountSession.id != keep)
    for session_id in db.scalars(query).all():
        # The expiry sweep also locks by primary key before changing secondary indexes.
        session = db.get(AccountSession, session_id, with_for_update=True, populate_existing=True)
        if session is not None and session.account_id == account_id:
            db.delete(session)


def record_account(db: Session, account: Account, action: str, *, source: str = "app") -> None:
    activity.record(
        db, action=f"account.{action}", entity_type="account", entity_id=account.id,
        changes={}, operation_id=activity.new_operation_id(), source=source,
    )

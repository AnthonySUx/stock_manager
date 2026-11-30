"""Credential verification, account locking and session lifecycle."""

import hashlib
import hmac
import secrets

from sqlalchemy import delete, inspect, select, update
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from stock_manager.api import activity
from stock_manager.api.account_limits import AccountLimits
from stock_manager.api.auth import AuthContext, SESSION_LIFETIME, invalid_session, token_digest
from stock_manager.api.auth_kdf import KEY_BYTES, SALT_BYTES, decode_base64url, encode_base64url
from stock_manager.api.errors import APIError
from stock_manager.api.models import Account, AccountSession, utcnow

_SCRYPT_N = 2**14
_SCRYPT_R = 8
_SCRYPT_P = 1
# Same parameters as a stored credential. The result can never authorize login.
_DUMMY_HASH = f"scrypt${_SCRYPT_N}${_SCRYPT_R}${_SCRYPT_P}${encode_base64url(bytes(SALT_BYTES))}${encode_base64url(bytes(KEY_BYTES))}"


def _invalid_key() -> APIError:
    return APIError(422, "auth_key_invalid", "Invalid authentication key or salt")


def parse_key(value: str, *, size: int = KEY_BYTES) -> bytes:
    try:
        return decode_base64url(value, size)
    except ValueError:
        raise _invalid_key() from None


def hash_key(key: bytes) -> str:
    salt = secrets.token_bytes(SALT_BYTES)
    digest = hashlib.scrypt(key, salt=salt, n=_SCRYPT_N, r=_SCRYPT_R, p=_SCRYPT_P, dklen=KEY_BYTES)
    return f"scrypt${_SCRYPT_N}${_SCRYPT_R}${_SCRYPT_P}${encode_base64url(salt)}${encode_base64url(digest)}"


def verify_key(key: bytes, stored_hash: str) -> bool:
    _, n, r, p, salt, digest = stored_hash.split("$")
    actual = hashlib.scrypt(
        key, salt=decode_base64url(salt, SALT_BYTES), n=int(n), r=int(r), p=int(p), dklen=KEY_BYTES,
    )
    return hmac.compare_digest(actual, decode_base64url(digest, KEY_BYTES))


def authenticate(db: Session, email: str, key: bytes) -> Account:
    account = lock_account(db, Account.email == email)
    valid = verify_key(key, account.auth_hash if account is not None else _DUMMY_HASH)
    if not valid or account is None:
        raise APIError(401, "login_invalid", "Invalid login credentials")
    return account


def lock_account(db: Session, predicate) -> Account | None:
    # SQLite does not support SELECT FOR UPDATE. Acquire its write lock first.
    if db.get_bind().dialect.name == "sqlite":
        db.execute(update(Account).where(predicate).values(id=Account.id))
    return db.scalar(select(Account).where(predicate).with_for_update().execution_options(populate_existing=True))


def lock_current_account(db: Session, auth: AuthContext) -> tuple[Account, int]:
    account_id = inspect(auth.account).identity[0]
    session_id = inspect(auth.session).identity[0]
    account = lock_account(db, Account.id == account_id)
    session = db.scalar(
        select(AccountSession.id).where(
            AccountSession.id == session_id,
            AccountSession.account_id == account_id,
            AccountSession.last_used_at > utcnow() - SESSION_LIFETIME,
        ).with_for_update()
    )
    if account is None or session is None:
        raise invalid_session()
    return account, session_id


def confirm_key(account: Account, value: str, limits: AccountLimits) -> None:
    with limits.confirmation_attempt(account.id):
        if not verify_key(parse_key(value), account.auth_hash):
            raise _invalid_key()


def flush_unique_email(db: Session) -> None:
    try:
        db.flush()
    except IntegrityError:
        db.rollback()
        raise APIError(409, "email_taken", "Email address is already in use") from None


def new_session(db: Session, account: Account, device_name: str) -> str:
    token = secrets.token_urlsafe(KEY_BYTES)
    db.add(AccountSession(account_id=account.id, token_hash=token_digest(token), device_name=device_name))
    return token


def revoke_sessions(db: Session, account_id: int, *, keep: int | None = None) -> None:
    statement = delete(AccountSession).where(AccountSession.account_id == account_id)
    if keep is not None:
        statement = statement.where(AccountSession.id != keep)
    db.execute(statement)


def record_account(db: Session, account: Account, action: str, *, source: str = "app") -> None:
    activity.record(
        db, action=f"account.{action}", entity_type="account", entity_id=account.id,
        changes={}, operation_id=activity.new_operation_id(), source=source,
    )


def set_credential(account: Account, salt: str, key: str) -> None:
    parse_key(salt, size=SALT_BYTES)
    account.auth_hash = hash_key(parse_key(key))
    account.client_salt = salt

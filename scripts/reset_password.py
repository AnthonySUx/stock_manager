"""Interactively reset an account password from the server shell."""

import getpass
import secrets
import warnings

from sqlalchemy.orm import Session

from stock_manager.api.account_services import lock_account, record_account, revoke_sessions, set_credential
from stock_manager.api.auth_kdf import SALT_BYTES, derive_client_keys, encode_base64url
from stock_manager.api.models import Account


def reset_account_password(db: Session, email: str, password: str) -> bool:
    account = lock_account(db, Account.email == email.strip().lower())
    if account is None:
        db.rollback()
        return False
    salt = secrets.token_bytes(SALT_BYTES)
    key, _ = derive_client_keys(password, salt, account.client_iterations)
    set_credential(account, encode_base64url(salt), encode_base64url(key))
    revoke_sessions(db, account.id)
    record_account(db, account, "password_reset", source="system")
    db.commit()
    return True


def main() -> int:
    from stock_manager.api.db import SessionLocal

    email = input("Account email: ")
    try:
        with warnings.catch_warnings():
            warnings.simplefilter("error", getpass.GetPassWarning)
            password = getpass.getpass("New password: ")
            confirmation = getpass.getpass("Confirm new password: ") if password else ""
    except getpass.GetPassWarning:
        print("Run password reset in an interactive terminal with hidden input.")
        return 1
    if not password or password != confirmation:
        print("Enter a non-empty password and matching confirmation.")
        return 1
    with SessionLocal() as db:
        if not reset_account_password(db, email, password):
            print("Account could not be found.")
            return 1
    print("Password reset. All previous sessions were revoked.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

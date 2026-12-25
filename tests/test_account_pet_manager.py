"""Contracts for Stock Manager's Pet Manager account endpoints."""

from datetime import timedelta, timezone

import jwt
import pytest
from fastapi.testclient import TestClient
from sqlalchemy import select

from stock_manager.api.auth import SESSION_LIFETIME
from stock_manager.api.main import create_app
from stock_manager.api.models import AccountSession, utcnow
from stock_manager.api.routers import accounts
from tests.conftest import TEST_API_TOKEN
from tests.test_accounts import bearer, credentials, register


CONFIRMATIONS = "/api/account/confirmations"
CONFIRMATION_ENV = "PET_MANAGER_CONFIRMATION_KEY"
CONFIRMATION_KEY = "disposable-confirmation-signing-key-for-tests"
MISSING = {"code": "not_found", "params": {}, "detail": "Not Found"}
INVALID_SESSION = {"code": "session_invalid", "params": {}, "detail": "Missing, invalid or expired session"}
INVALID_ACCOUNT_REQUEST = {"code": "validation_error", "params": {}, "detail": "Invalid account request"}
WRONG_KEY = {"code": "auth_key_invalid", "params": {}, "detail": "Invalid authentication key or salt"}


@pytest.fixture
def confirmation_key(monkeypatch):
    monkeypatch.setenv(CONFIRMATION_ENV, CONFIRMATION_KEY)
    return CONFIRMATION_KEY


def _owner(client):
    keys = credentials()
    registered = register(client, **keys)
    assert registered.status_code == 201
    return bearer(registered.json()["token"]), keys["auth_key"]


def _confirmation_body(auth_key):
    return {"auth_key": auth_key, "action": "pet_manager.remove_member", "space_id": 1234, "member_id": 5678}


def _decode(confirmation, key=CONFIRMATION_KEY):
    claims = ["iss", "aud", "sub", "action", "space_id", "member_id", "iat", "exp"]
    return jwt.decode(
        confirmation, key, algorithms=["HS256"], issuer="stock_manager", audience="pet_manager",
        options={"require": claims},
    )


def test_pet_confirmation_claims_have_exact_duration_and_action(confirmation_key, client, monkeypatch, caplog):
    session, auth_key = _owner(client)
    account_id = client.get("/api/account", headers=session).json()["id"]
    body = _confirmation_body(auth_key)
    now = utcnow().replace(microsecond=987654)
    monkeypatch.setattr(accounts, "utcnow", lambda: now)
    response = client.post(CONFIRMATIONS, headers=session, json=body)
    assert response.status_code == 201
    assert response.headers["cache-control"] == "no-store"
    result = response.json()
    issued_at = now.replace(tzinfo=timezone.utc, microsecond=0)
    expires_at = issued_at + timedelta(seconds=300)
    assert set(result) == {"confirmation", "expires_at"}
    assert result["expires_at"] == expires_at.isoformat().replace("+00:00", "Z")
    token = result["confirmation"]
    assert jwt.get_unverified_header(token) == {"alg": "HS256", "typ": "JWT"}
    assert _decode(token) == {
        "iss": "stock_manager", "aud": "pet_manager", "sub": str(account_id), "action": body["action"],
        "space_id": body["space_id"], "member_id": body["member_id"],
        "iat": int(issued_at.timestamp()), "exp": int(expires_at.timestamp()),
    }
    assert auth_key not in response.text
    assert auth_key not in caplog.text
    assert token not in caplog.text

    other = client.post(CONFIRMATIONS, headers=session, json={**body, "space_id": 10})
    assert other.status_code == 201
    header, _, signature = token.split(".")
    _, changed_payload, _ = other.json()["confirmation"].split(".")
    with pytest.raises(jwt.InvalidSignatureError):
        _decode(".".join((header, changed_payload, signature)))
    with pytest.raises(jwt.InvalidSignatureError):
        _decode(token, "another-disposable-signing-key-for-tests")

    monkeypatch.setattr(accounts, "utcnow", lambda: now - timedelta(seconds=300))
    expired = client.post(CONFIRMATIONS, headers=session, json=body)
    assert expired.status_code == 201
    with pytest.raises(jwt.ExpiredSignatureError):
        _decode(expired.json()["confirmation"])


def test_pet_confirmation_strict_fields_and_sanitized_errors(confirmation_key, client, caplog):
    session, auth_key = _owner(client)
    body = _confirmation_body(auth_key)
    for invalid in (
        {**body, "extra": auth_key},
        {**body, "action": "pet_manager.invite"},
        {**body, "space_id": "1234"},
        {**body, "space_id": 12.0},
        {**body, "space_id": 2**31},
        {**body, "space_id": 0},
        {**body, "member_id": True},
        {**body, "member_id": -1},
        {**body, "member_id": 2**31},
        {**body, "auth_key": {"secret": auth_key}},
        {"auth_key": auth_key},
    ):
        response = client.post(CONFIRMATIONS, headers=session, json=invalid)
        assert response.status_code == 422
        assert response.json() == INVALID_ACCOUNT_REQUEST
        assert auth_key not in response.text
    assert auth_key not in caplog.text


def test_pet_confirmation_shares_password_limit(confirmation_key, client, caplog, monkeypatch):
    session, auth_key = _owner(client)
    wrong_key = credentials("other password")["auth_key"]
    body = _confirmation_body(wrong_key)
    monkeypatch.setattr(client.app.state.account_limits, "clock", lambda: 100)
    for attempt in range(5):
        if attempt == 0:
            response = client.post(
                "/api/account/sessions/revoke-others", headers=session, json={"auth_key": wrong_key},
            )
        else:
            response = client.post(CONFIRMATIONS, headers=session, json=body)
        assert response.status_code == 422
        assert response.json() == WRONG_KEY
        assert wrong_key not in response.text

    locked_confirmation = client.post(CONFIRMATIONS, headers=session, json=_confirmation_body(auth_key))
    locked_existing = client.post("/api/account/sessions/revoke-others", headers=session, json={"auth_key": auth_key})
    for locked in (locked_confirmation, locked_existing):
        assert locked.status_code == 429
        assert locked.json() == {"code": "login_locked", "params": {"retry_after": 900}, "detail": "Too many attempts"}
    assert wrong_key not in caplog.text
    assert auth_key not in caplog.text


def test_pet_confirmation_rejects_expired_session(confirmation_key, client, db_session):
    session, auth_key = _owner(client)
    # MySQL stores this timestamp to whole seconds and can round a boundary value up.
    expired_at = utcnow().replace(microsecond=0) - SESSION_LIFETIME - timedelta(seconds=1)
    db_session.scalar(select(AccountSession)).last_used_at = expired_at
    db_session.commit()
    response = client.post(CONFIRMATIONS, headers=session, json=_confirmation_body(auth_key))
    assert response.status_code == 401
    assert response.json() == INVALID_SESSION


@pytest.fixture
def blank_confirmation_key(monkeypatch):
    monkeypatch.setenv(CONFIRMATION_ENV, "  ")


def test_pet_confirmation_disabled_without_signing_key(client):
    session, auth_key = _owner(client)
    for headers in ({}, session):
        response = client.post(CONFIRMATIONS, headers=headers, json=_confirmation_body(auth_key))
        assert response.status_code == 404
        assert response.json() == MISSING
    response = client.post(CONFIRMATIONS, content=b"{malformed", headers={"Content-Type": "application/json"})
    assert response.status_code == 404
    assert response.json() == MISSING


def test_pet_confirmation_disabled_with_blank_signing_key(blank_confirmation_key, client):
    response = client.post(CONFIRMATIONS, json={})
    assert response.status_code == 404
    assert response.json() == MISSING


@pytest.mark.parametrize("collision", [None, "AUTH_SECRET", "API_TOKEN"])
def test_startup_rejects_bad_confirmation_key(monkeypatch, collision):
    value = CONFIRMATION_KEY if collision else "do-not-expose"
    monkeypatch.setenv("API_TOKEN", TEST_API_TOKEN)
    monkeypatch.setenv(CONFIRMATION_ENV, value)
    if collision:
        monkeypatch.setenv(collision, value)
    with pytest.raises(RuntimeError, match=CONFIRMATION_ENV) as error:
        with TestClient(create_app()):
            pass
    assert value not in str(error.value)

"""Contracts for Stock Manager's Pet Manager account endpoints."""

from datetime import timedelta, timezone

import jwt
import pytest
from fastapi.testclient import TestClient
from sqlalchemy import event, select
from sqlalchemy.exc import OperationalError

from stock_manager.api.auth import SESSION_LIFETIME
from stock_manager.api.main import create_app
from stock_manager.api.models import AccountSession, utcnow
from stock_manager.api.routers import accounts
from tests.conftest import TEST_API_TOKEN
from tests.test_accounts import bearer, credentials, register


CONFIRMATIONS = "/api/account/confirmations"
CONFIRMATION_ENV = "PET_MANAGER_CONFIRMATION_KEY"
CONFIRMATION_KEY = "disposable-confirmation-signing-key-for-tests"
EXISTS = "/api/internal/accounts/exists"
SERVICE_ENV = "PET_MANAGER_SERVICE_KEY"
SERVICE_KEY = "disposable-internal-bearer-key-for-tests"
MISSING = {"code": "not_found", "params": {}, "detail": "Not Found"}
INVALID_SESSION = {"code": "session_invalid", "params": {}, "detail": "Missing, invalid or expired session"}
INVALID_ACCOUNT_REQUEST = {"code": "validation_error", "params": {}, "detail": "Invalid account request"}
INVALID_REQUEST = {"code": "validation_error", "params": {}, "detail": "Invalid request"}
INVALID_SERVICE_KEY = {"code": "service_key_invalid", "params": {}, "detail": "Invalid service key"}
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


@pytest.fixture
def service_headers(monkeypatch):
    monkeypatch.setenv(SERVICE_ENV, SERVICE_KEY)
    return bearer(SERVICE_KEY)


def test_pet_internal_lookup_returns_sorted_existing_ids_in_one_query(service_headers, client, db_session):
    account_ids = []
    for email in ("first@example.test", "second@example.test", "deleted@example.test"):
        registered = register(client, email)
        assert registered.status_code == 201
        session = bearer(registered.json()["token"])
        account_ids.append(client.get("/api/account", headers=session).json()["id"])
    deleted = client.request("DELETE", "/api/account", headers=session, json={"auth_key": credentials()["auth_key"]})
    assert deleted.status_code == 204

    requested = list(range(account_ids[0] + 499, account_ids[0] - 1, -1))
    assert len(requested) == 500 and set(account_ids) <= set(requested)
    queries = []

    def record(_connection, _cursor, statement, _parameters, _context, _multiple):
        queries.append(statement)

    engine = db_session.get_bind()
    event.listen(engine, "before_cursor_execute", record)
    try:
        response = client.post(EXISTS, headers=service_headers, json={"account_ids": requested})
    finally:
        event.remove(engine, "before_cursor_execute", record)
    assert response.status_code == 200
    assert response.json() == {"existing": sorted(account_ids[:2])}
    assert len(queries) == 1
    assert queries[0].startswith("SELECT accounts.id")

    response = client.post(EXISTS, headers=service_headers, json={"account_ids": [account_ids[1]]})
    assert response.status_code == 200
    assert response.json() == {"existing": [account_ids[1]]}
    response = client.post(EXISTS, headers=service_headers, json={"account_ids": [account_ids[2]]})
    assert response.status_code == 200
    assert response.json() == {"existing": []}


def test_pet_internal_lookup_rejects_invalid_ids_without_echoing_them(service_headers, client):
    private_value = "untrusted-query-text"
    for invalid in ([], list(range(1, 502)), [1, 1], [0], [-1], [2**31], [True], [1.0], ["1"], [private_value]):
        response = client.post(EXISTS, headers=service_headers, json={"account_ids": invalid})
        assert response.status_code == 422
        assert response.json() == INVALID_REQUEST
        assert private_value not in response.text
    response = client.post(EXISTS, headers=service_headers, json={"account_ids": [1], "extra": private_value})
    assert response.status_code == 422
    assert response.json() == INVALID_REQUEST
    response = client.post(EXISTS, content=b"{malformed", headers={**service_headers, "Content-Type": "application/json"})
    assert response.status_code == 422
    assert response.json() == INVALID_REQUEST


@pytest.mark.parametrize("auth_disabled", [False, True])
def test_pet_internal_lookup_requires_its_bearer_before_body_validation(service_headers, client, monkeypatch, auth_disabled):
    session, _ = _owner(client)
    monkeypatch.setenv("API_AUTH_DISABLED", str(auth_disabled).lower())
    for headers in (None, session, bearer(TEST_API_TOKEN), bearer("wrong-private-key")):
        request = client.build_request(
            "POST", EXISTS, content=b"{malformed", headers={**(headers or {}), "Content-Type": "application/json"},
        )
        if headers is None:
            del request.headers["authorization"]
        response = client.send(request)
        assert response.status_code == 401
        assert response.json() == INVALID_SERVICE_KEY
    assert client.post(EXISTS, headers=service_headers, json={"account_ids": [2147483647]}).status_code == 200


def test_pet_internal_lookup_database_error_has_no_partial_success(service_headers, client, db_session, monkeypatch, caplog):
    def fail(_statement):
        raise OperationalError(None, None, RuntimeError("private database diagnostic"))

    monkeypatch.setattr(db_session, "scalars", fail)
    response = client.post(EXISTS, headers=service_headers, json={"account_ids": [1]})
    assert response.status_code == 500
    assert response.json() == {"code": "internal_error", "params": {}, "detail": "Internal Server Error"}
    assert "OperationalError" in caplog.text
    assert "private database diagnostic" not in caplog.text
    assert SERVICE_KEY not in caplog.text


def test_pet_internal_lookup_disabled_independently_of_confirmation(confirmation_key, client):
    response = client.post(EXISTS, content=b"{malformed", headers={"Content-Type": "application/json"})
    assert response.status_code == 404
    assert response.json() == MISSING
    session, auth_key = _owner(client)
    assert client.post(CONFIRMATIONS, headers=session, json=_confirmation_body(auth_key)).status_code == 201


def test_pet_service_key_does_not_enable_confirmation(service_headers, client):
    assert client.post(EXISTS, headers=service_headers, json={"account_ids": [1]}).status_code == 200
    response = client.post(CONFIRMATIONS, content=b"{malformed", headers={"Content-Type": "application/json"})
    assert response.status_code == 404
    assert response.json() == MISSING


@pytest.fixture
def blank_service_key(monkeypatch):
    monkeypatch.setenv(SERVICE_ENV, "  ")


def test_pet_internal_lookup_disabled_with_blank_service_key(blank_service_key, client):
    response = client.post(EXISTS, headers=bearer(SERVICE_KEY), json={"account_ids": [1]})
    assert response.status_code == 404
    assert response.json() == MISSING


def test_pet_validation_errors_are_sanitized_under_a_proxy_path(confirmation_key, service_headers, client):
    session, auth_key = _owner(client)
    prefixed = TestClient(client.app, root_path="/stock")
    confirmation = prefixed.post(
        "/stock" + CONFIRMATIONS, headers={**session, "Content-Type": "application/json"},
        content=f'{{"auth_key":"{auth_key}",',
    )
    lookup = prefixed.post("/stock" + EXISTS, headers=service_headers, json={"account_ids": [SERVICE_KEY]})
    assert (confirmation.status_code, confirmation.json()) == (422, INVALID_ACCOUNT_REQUEST)
    assert (lookup.status_code, lookup.json()) == (422, INVALID_REQUEST)
    assert auth_key not in confirmation.text
    assert SERVICE_KEY not in lookup.text


@pytest.mark.parametrize("collision", [None, "AUTH_SECRET", "API_TOKEN", CONFIRMATION_ENV])
def test_startup_rejects_bad_service_key(monkeypatch, collision):
    value = SERVICE_KEY if collision else "do-not-expose"
    monkeypatch.setenv("API_TOKEN", TEST_API_TOKEN)
    monkeypatch.setenv(SERVICE_ENV, value)
    if collision:
        monkeypatch.setenv(collision, value)
    with pytest.raises(RuntimeError, match=SERVICE_ENV) as error:
        with TestClient(create_app()):
            pass
    assert value not in str(error.value)

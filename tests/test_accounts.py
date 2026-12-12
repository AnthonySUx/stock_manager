"""Personal accounts, credential derivation and per-device authorization."""

from datetime import timedelta
from hashlib import sha256

import pytest
from fastapi.testclient import TestClient
from sqlalchemy import select

from stock_manager.api import account_services, auth
from stock_manager.api.auth_kdf import DEFAULT_CLIENT_ITERATIONS, derive_client_keys, encode_base64url
from stock_manager.api.main import app
from stock_manager.api.models import Account, AccountSession, ActivityLog, utcnow
from tests.conftest import TEST_API_TOKEN, test_engine as _test_engine


def credentials(password="test-password", salt=bytes(range(16)), iterations=DEFAULT_CLIENT_ITERATIONS):
    key, _ = derive_client_keys(password, salt, iterations)
    return {"salt": encode_base64url(salt), "auth_key": encode_base64url(key)}


def register(client, email="owner@example.test", **overrides):
    body = {
        "email": email, "display_name": "Owner", "device_name": "Test device", **credentials(), **overrides,
    }
    return client.post("/api/auth/register", json=body)


def login(client, email="owner@example.test", key=None, device="Second device"):
    return client.post("/api/auth/login", json={
        "email": email, "auth_key": key or credentials()["auth_key"], "device_name": device,
    })


def bearer(token):
    return {"Authorization": f"Bearer {token}"}


def test_display_name_limit_for_registration_and_profile_updates(client, db_session):
    too_long = "名" * 31
    response = register(client, display_name=too_long)
    assert (response.status_code, response.json()["code"]) == (422, "validation_error")
    assert response.json()["params"] == {}

    device = "機" * 100
    response = register(client, display_name="名" * 30, device_name=device)
    assert response.status_code == 201
    assert db_session.scalar(select(AccountSession.device_name)) == device
    headers = bearer(response.json()["token"])

    response = client.patch("/api/account", headers=headers, json={"display_name": too_long})
    assert (response.status_code, response.json()["code"]) == (422, "validation_error")
    assert response.json()["params"] == {}
    name = "新" * 30
    response = client.patch("/api/account", headers=headers, json={"display_name": name})
    assert response.status_code == 200 and response.json()["display_name"] == name


def test_registration_prelogin_login_logout_and_scope(client, db_session, monkeypatch):
    email = "  OWNER@Example.Test  "
    keys = credentials()
    response = register(client, email, **keys)
    assert response.status_code == 201
    original = response.json()["token"]
    account = db_session.scalar(select(Account))
    session = db_session.scalar(select(AccountSession))
    assert account.email == email.strip().lower()
    assert account.auth_hash.startswith("scrypt$16384$8$1$")
    assert keys["auth_key"] not in account.auth_hash
    assert session.token_hash == sha256(original.encode()).hexdigest()
    assert session.device_name == "Test device"

    # Changing the server default does not change existing clients' credentials.
    monkeypatch.setenv("AUTH_CLIENT_ITERATIONS", "700000")
    assert client.post("/api/auth/prelogin", json={"email": email}).json() == {
        "salt": keys["salt"], "iterations": DEFAULT_CLIENT_ITERATIONS,
    }
    unknown = client.post("/api/auth/prelogin", json={"email": " Other@Example.Test "}).json()
    assert unknown["iterations"] == 700_000
    assert unknown["salt"] != keys["salt"]
    assert unknown == client.post("/api/auth/prelogin", json={"email": "other@example.test"}).json()
    assert client.post("/api/auth/prelogin", json={"email": "third@example.test"}).json()["salt"] != unknown["salt"]

    token = login(client, email, keys["auth_key"]).json()["token"]
    assert token != original
    assert client.get("/api/account", headers=bearer(token)).json() == {
        "id": account.id, "display_name": "Owner", "ui_locale": "zh-CN",
    }
    profile = client.patch("/api/account", headers=bearer(token), json={"display_name": "New name", "ui_locale": "en"})
    assert profile.json() == {"id": account.id, "display_name": "New name", "ui_locale": "en"}

    missing_space = client.get("/api/items", headers=bearer(token))
    assert (missing_space.status_code, missing_space.json()["code"]) == (422, "space_required")
    monkeypatch.setenv("API_AUTH_DISABLED", "true")
    missing_space = client.get("/api/items", headers=bearer(token))
    assert (missing_space.status_code, missing_space.json()["code"]) == (422, "space_required")
    own_space = client.get("/api/spaces", headers=bearer(token)).json()[0]["id"]
    assert client.get("/api/items", headers={**bearer(token), "X-Space-Id": str(own_space)}).status_code == 200
    denied = client.get("/api/items", headers={**bearer(token), "X-Space-Id": "2147483647"})
    assert (denied.status_code, denied.json()["code"]) == (404, "space_not_found")
    monkeypatch.delenv("API_AUTH_DISABLED")
    assert client.get("/api/items").status_code == 200
    assert client.get("/api/health", headers=bearer(token)).status_code == 200
    assert client.get("/api/account", headers=bearer(TEST_API_TOKEN)).json()["code"] == "session_invalid"

    assert client.post("/api/auth/logout", headers=bearer(token)).status_code == 204
    assert client.get("/api/account", headers=bearer(token)).json()["code"] == "session_invalid"
    business = client.get("/api/items", headers={**bearer(token), "X-Space-Id": str(own_space)})
    assert (business.status_code, business.json()["code"]) == (401, "session_invalid")
    assert client.get("/api/account", headers=bearer(original)).status_code == 200
    duplicate = register(client, "owner@example.test", **keys)
    assert duplicate.status_code == 409
    assert duplicate.json()["code"] == "email_taken"
    assert "owner@example.test" not in duplicate.text


def test_account_mutations_require_current_key_and_keep_other_accounts(client, db_session):
    original = credentials()
    replacement = credentials("second password", salt=b"\xff" * 16)
    third = credentials("third password")
    first = bearer(register(client, **original).json()["token"])
    other = bearer(login(client, key=original["auth_key"]).json()["token"])
    independent = bearer(register(client, "another@example.test", **third).json()["token"])

    payload = {**replacement, "current_auth_key": third["auth_key"]}
    response = client.post("/api/account/password", headers=first, json=payload)
    assert response.status_code == 422
    assert response.json()["code"] == "auth_key_invalid"
    assert client.get("/api/account", headers=other).status_code == 200

    payload["current_auth_key"] = original["auth_key"]
    assert client.post("/api/account/password", headers=first, json=payload).status_code == 204
    assert client.get("/api/account", headers=other).json()["code"] == "session_invalid"
    assert client.get("/api/account", headers=first).status_code == 200
    assert login(client, key=original["auth_key"]).json()["code"] == "login_invalid"
    other = bearer(login(client, key=replacement["auth_key"]).json()["token"])
    space_id = client.get("/api/spaces", headers=other).json()[0]["id"]
    other_business = {**other, "X-Space-Id": str(space_id)}

    for method, path in (("POST", "/api/account/sessions/revoke-others"), ("DELETE", "/api/account")):
        response = client.request(method, path, headers=first, json={"auth_key": original["auth_key"]})
        assert response.status_code == 422
        assert response.json()["code"] == "auth_key_invalid"
    assert client.get("/api/account", headers=other).status_code == 200
    assert client.get("/api/items", headers=other_business).status_code == 200
    current = {"auth_key": replacement["auth_key"]}
    assert client.post("/api/account/sessions/revoke-others", headers=first, json=current).status_code == 204
    assert client.get("/api/account", headers=other).json()["code"] == "session_invalid"
    business = client.get("/api/items", headers=other_business)
    assert (business.status_code, business.json()["code"]) == (401, "session_invalid")
    assert client.get("/api/account", headers=first).status_code == 200

    # Observe the two account operations before deletion removes their private history.
    actions = {row.action for row in db_session.scalars(select(ActivityLog).execution_options(space_bypass=True))}
    assert client.request("DELETE", "/api/account", headers=first, json=current).status_code == 204
    assert client.get("/api/account", headers=first).json()["code"] == "session_invalid"
    assert client.get("/api/account", headers=independent).status_code == 200
    assert db_session.scalar(select(Account).where(Account.email == "owner@example.test")) is None
    actions.update(row.action for row in db_session.scalars(select(ActivityLog).execution_options(space_bypass=True)))
    assert {"account.password_change", "account.sessions_revoke", "account.delete"} <= actions


def test_login_lock_and_unknown_email_uses_scrypt(client, monkeypatch):
    key = credentials()["auth_key"]
    other_key = credentials("wrong")["auth_key"]
    register(client, auth_key=key)
    now = 0.0
    monkeypatch.setattr(client.app.state.account_limits, "clock", lambda: now)
    original_scrypt = account_services.hashlib.scrypt
    calls = []

    def trace_scrypt(*args, **kwargs):
        calls.append({name: kwargs[name] for name in ("n", "r", "p")})
        return original_scrypt(*args, **kwargs)

    monkeypatch.setattr(account_services.hashlib, "scrypt", trace_scrypt)
    unknown = login(client, "absent@example.test", key)
    for _ in range(5):
        known = login(client, key=other_key)
        assert known.status_code == unknown.status_code == 401
        assert known.json() == unknown.json()
    locked = login(client, key=key)
    assert locked.status_code == 429
    assert locked.json()["code"] == "login_locked"
    assert locked.json()["params"] == {"retry_after": 900}
    assert calls == [{"n": 16384, "r": 8, "p": 1}] * 6
    now += 900
    assert login(client, key=key).status_code == 200


def test_sliding_expiry_and_hourly_prune(client, db_session, monkeypatch):
    token = register(client).json()["token"]
    headers = bearer(token)
    row = db_session.scalar(select(AccountSession))
    # MySQL 的会话时间字段只保留到秒。
    starting_at = utcnow().replace(microsecond=0)
    row.last_used_at = starting_at
    db_session.commit()

    now = starting_at + timedelta(minutes=59)
    monkeypatch.setattr(auth, "utcnow", lambda: now)
    assert client.get("/api/account", headers=headers).status_code == 200
    db_session.refresh(row)
    assert row.last_used_at == starting_at

    now = starting_at + timedelta(hours=1)
    assert client.get("/api/account", headers=headers).status_code == 200
    refreshed_at = now
    row = db_session.scalar(select(AccountSession))
    assert row.last_used_at == refreshed_at
    now += timedelta(days=90)
    assert client.get("/api/account", headers=headers).json()["code"] == "session_invalid"
    business = client.get("/api/items", headers=headers)
    assert (business.status_code, business.json()["code"]) == (401, "session_invalid")

    monkeypatch.setattr("stock_manager.api.ai_job_runner.utcnow", lambda: now)
    db_session.rollback()
    client.app.state.ai_jobs.prune()
    assert db_session.scalar(select(AccountSession)) is None


def test_account_errors_and_activity_redact_input(client, db_session):
    email = "private@example.test"
    key = credentials()
    registered = register(client, email, **key).json()
    response = client.post("/api/auth/login", json={"email": email, "auth_key": [key], "device_name": []})
    assert response.status_code == 422
    assert response.json()["code"] == "validation_error"
    invalid = register(client, email, **{**key, "salt": key["salt"] + "="})
    assert invalid.status_code == 422
    assert invalid.json()["code"] == "auth_key_invalid"
    rows = list(db_session.scalars(select(ActivityLog).execution_options(space_bypass=True)))
    for secret in (email, *key.values(), registered["token"]):
        assert secret not in (response.text + invalid.text + str([row.changes for row in rows]))
    assert rows[0].changes == {}
    assert rows[0].member_id is None


def test_legacy_flag_disables_shared_token_but_keeps_sessions(client, monkeypatch):
    token = register(client).json()["token"]
    monkeypatch.setenv("LEGACY_API_TOKEN_ENABLED", "false")
    assert client.get("/api/items").status_code == 401
    assert client.get("/api/account", headers=bearer(token)).status_code == 200


def test_auth_secret_required_even_in_development(monkeypatch):
    monkeypatch.setattr("stock_manager.api.main.engine", _test_engine)
    monkeypatch.setenv("API_AUTH_DISABLED", "true")
    monkeypatch.delenv("AUTH_SECRET")
    with pytest.raises(RuntimeError, match="AUTH_SECRET is required"):
        with TestClient(app):
            pass


def test_password_confirmation_lock_is_shared_and_expires(client, monkeypatch):
    keys = credentials()
    other_keys = credentials("other account password")
    wrong_key = credentials("wrong password")["auth_key"]
    first = bearer(register(client, **keys).json()["token"])
    second = bearer(register(client, "another@example.test", **other_keys).json()["token"])
    now = 100.0
    monkeypatch.setattr(client.app.state.account_limits, "clock", lambda: now)

    # Successful confirmations do not spend the account's budget.
    for _ in range(5):
        response = client.post("/api/account/sessions/revoke-others", headers=first, json={"auth_key": keys["auth_key"]})
        assert response.status_code == 204

    attempts = (
        ("POST", "/api/account/password", {**keys, "current_auth_key": wrong_key}),
        ("POST", "/api/account/sessions/revoke-others", {"auth_key": wrong_key}),
        ("DELETE", "/api/account", {"auth_key": wrong_key}),
        ("POST", "/api/account/sessions/revoke-others", {"auth_key": wrong_key}),
        ("DELETE", "/api/account", {"auth_key": wrong_key}),
    )
    for method, path, body in attempts:
        response = client.request(method, path, headers=first, json=body)
        assert response.status_code == 422
        assert response.json()["code"] == "auth_key_invalid"

    locked = client.post("/api/account/password", headers=first, json={**keys, "current_auth_key": keys["auth_key"]})
    assert locked.status_code == 429
    assert locked.json()["code"] == "login_locked"
    assert locked.json()["params"] == {"retry_after": 900}
    response = client.post(
        "/api/account/sessions/revoke-others", headers=second, json={"auth_key": other_keys["auth_key"]},
    )
    assert response.status_code == 204

    now += 900
    response = client.post("/api/account/sessions/revoke-others", headers=first, json={"auth_key": keys["auth_key"]})
    assert response.status_code == 204


def _prefill_login_ip(client, ip, attempts=50):
    for _ in range(attempts):
        client.app.state.account_limits.charge(("login_ip", ip, 900, 50), code="login_locked")


def _login_from_proxy(client, email, header_value):
    return client.post(
        "/api/auth/login",
        headers={"CF-Connecting-IP": header_value},
        json={"email": email, "device_name": "Test device", "auth_key": encode_base64url(bytes(32))},
    )


def test_login_ignores_proxy_header_by_default(client):
    _prefill_login_ip(client, "testclient")
    result = _login_from_proxy(client, "one@example.test", "198.51.100.1")
    assert result.status_code == 429
    assert result.json()["code"] == "login_locked"


def test_login_counts_the_first_trusted_proxy_ip_separately(client, monkeypatch):
    monkeypatch.setenv("TRUSTED_PROXY_IP_HEADER", "CF-Connecting-IP")
    _prefill_login_ip(client, "198.51.100.1", attempts=49)
    assert _login_from_proxy(client, "one@example.test", " 198.51.100.1 , 198.51.100.2 ").status_code == 401
    blocked = _login_from_proxy(client, "two@example.test", "198.51.100.1")
    assert blocked.status_code == 429
    assert blocked.json()["code"] == "login_locked"
    assert _login_from_proxy(client, "three@example.test", "198.51.100.2").status_code == 401


def test_login_uses_connection_ip_when_trusted_proxy_header_is_empty_or_invalid(client, monkeypatch):
    monkeypatch.setenv("TRUSTED_PROXY_IP_HEADER", "CF-Connecting-IP")
    _prefill_login_ip(client, "testclient")
    for value in ("", "invalid, 198.51.100.1", "fe80::1%eth0"):
        result = _login_from_proxy(client, "one@example.test", value)
        assert result.status_code == 429
        assert result.json()["code"] == "login_locked"

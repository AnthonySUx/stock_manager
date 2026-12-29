"""Shared-account login and local device lifecycles."""

import asyncio
import re
from concurrent.futures import ThreadPoolExecutor
from datetime import timedelta
from threading import Event
from uuid import uuid4

import httpx
import pytest
from sqlalchemy import func, select

from stock_manager.api import account_service
from stock_manager.api.models import Account, AccountSession, DeletedSubject, Space
from tests.account_fixture import (
    NOTIFY_ROLLED_KEY, PET_KEY, PET_ROLLED_KEY, SERVICE_ID, assert_response, bearer, notice,
)

REDEEM = "/internal/v1/grants/redeem"
STATUS = "/internal/v1/accounts/status"




def login(client, fake, name="Owner", **extra):
    response = client.post("/api/auth/session", json=fake.issue_login(name, **extra))
    assert_response("/api/auth/session", "post", response, 201)
    client.portal.call(client.app.state.account_sync._queue.join)
    return response.json()


def status_and_error(response):
    return response.status_code, response.json()["code"]


def test_legacy_and_disabled_service(client, monkeypatch):
    assert client.get("/api/items").status_code == 200
    assert client.get("/api/auth/config").status_code == 404
    response = client.post("/api/auth/session", json={"code": "a" * 43, "verifier": "z" * 43, "device_name": "Phone"})
    assert_response("/api/auth/session", "post", response, 503)
    assert client.post("/api/internal/account-changed", content=b"{").status_code == 404
    assert client.post("/api/internal/households/list", content=b"{").status_code == 404
    sync = client.app.state.account_sync
    assert not sync._tasks
    response = client.get("/api/health/account-sync")
    assert response.status_code == 404
    monkeypatch.setattr(sync, "now", lambda: sync.started + timedelta(minutes=11))
    after_grace = client.get("/api/health/account-sync")
    assert (after_grace.status_code, after_grace.json()) == (404, response.json())


def test_config_login_and_local_device_operations(account_client, fake_account_service, db_session):
    client, fake = account_client, fake_account_service
    cfg = client.get("/api/auth/config")
    assert_response("/api/auth/config", "get", cfg, 200)
    assert cfg.json() == {"account_service_url": "http://account-service.test", "service_id": SERVICE_ID}
    rejected = client.post("/api/auth/session", json={"verifier": "private-marker"})
    assert_response("/api/auth/session", "post", rejected, 422)
    assert "private-marker" not in rejected.text

    one = login(client, fake)
    two = login(client, fake, display_name="Must not overwrite", locale="en")
    other = login(client, fake, "Another")
    assert one["account"] == two["account"]
    assert one["token"] != two["token"]
    assert db_session.scalar(select(func.count()).select_from(Account)) == 2
    assert db_session.scalar(select(func.count()).select_from(Space).where(Space.kind == "personal")) == 2
    assert one["token"] not in list(db_session.scalars(select(AccountSession.token_hash)))

    own = bearer(one["token"])
    response = client.get("/api/account", headers=own)
    assert_response("/api/account", "get", response, 200)
    assert response.json() == one["account"]
    for body, key in (({}, str(uuid4())), ({"ui_locale": "en"}, "invalid"), ({"display_name": None}, str(uuid4()))):
        assert_response("/api/account", "patch", client.patch(
            "/api/account", headers=own | {"Idempotency-Key": key}, json=body,
        ), 422)
    edited = client.patch("/api/account", headers=own | {"Idempotency-Key": str(uuid4())},
                          json={"ui_locale": "en", "display_name": "Updated"})
    assert_response("/api/account", "patch", edited, 200)
    assert edited.json()["display_name"] == "Updated"

    devices = client.get("/api/auth/sessions", headers=own)
    assert_response("/api/auth/sessions", "get", devices, 200)
    assert len(devices.json()) == 2 and sum(row["current"] for row in devices.json()) == 1
    foreign = client.get("/api/auth/sessions", headers=bearer(other["token"])).json()[0]["id"]
    for identifier in (foreign, 2**31 - 1):
        assert_response("/api/auth/sessions/{session_id}", "delete",
                        client.delete(f"/api/auth/sessions/{identifier}", headers=own), 204)
    assert client.get("/api/account", headers=bearer(other["token"])).status_code == 200
    assert_response("/api/auth/sessions/{session_id}", "delete",
                    client.delete("/api/auth/sessions/0", headers=own), 422)
    assert_response("/api/auth/sessions/revoke-others", "post",
                    client.post("/api/auth/sessions/revoke-others", headers=own), 204)
    assert status_and_error(client.get("/api/account", headers=bearer(two["token"]))) == (401, "session_invalid")
    assert_response("/api/auth/session", "delete", client.delete("/api/auth/session", headers=own), 204)
    assert_response("/api/auth/session", "delete", client.delete("/api/auth/session", headers=own), 401)


@pytest.mark.parametrize("error", [httpx.ReadTimeout("dropped"), httpx.ReadError("disconnected")])
def test_login_retries_same_redemption_without_database_connection(account_client, fake_account_service, db_engine, error):
    fake = fake_account_service
    fake.errors[REDEEM] = [error]

    async def no_db():
        assert db_engine.pool.checkedout() == 0

    fake.before_login_return = no_db
    login(account_client, fake)
    calls = [body for path, body in fake.requests if path == REDEEM]
    assert len(calls) == 2 and calls[0] == calls[1]


@pytest.mark.parametrize("response,expected", [
    (httpx.Response(403, json={"code": "grant_invalid", "params": {}, "detail": "Invalid grant"}), 401),
    (httpx.Response(401, json={"code": "service_key_invalid"}), 503),
    (httpx.Response(429), 503),
    (httpx.Response(500), 503),
    (httpx.Response(302, headers={"Location": "http://different.test/secret"}), 503),
    (httpx.Response(200, json=[]), 503),
    (httpx.Response(200, json={"service_id": SERVICE_ID}), 503),
])
def test_login_failure_mapping(account_client, fake_account_service, response, expected, caplog):
    fake = fake_account_service
    fake.errors[REDEEM] = [response]
    request = fake.issue_login()
    actual = account_client.post("/api/auth/session", json=request)
    assert_response("/api/auth/session", "post", actual, expected)
    assert request["code"] not in caplog.text and request["verifier"] not in caplog.text


def test_wrong_service_identity_and_local_stale_or_deleted_login(account_client, fake_account_service, db_session):
    client, fake = account_client, fake_account_service
    wrong = client.post("/api/auth/session", json=fake.issue_login(service_id=str(uuid4())))
    assert_response("/api/auth/session", "post", wrong, 503)
    account = login(client, fake, "Existing", version=2)
    stale = client.post("/api/auth/session", json=fake.issue_login("Existing", version=1))
    assert_response("/api/auth/session", "post", stale, 401)
    row = db_session.get(Account, account["account"]["id"])
    row.state = "deleted"
    db_session.commit()
    deleted = client.post("/api/auth/session", json=fake.issue_login("Existing", version=3))
    assert_response("/api/auth/session", "post", deleted, 401)
    deleted_subject = fake.subject("Deleted")
    db_session.add(DeletedSubject(subject=deleted_subject))
    db_session.commit()
    tombstone = client.post("/api/auth/session", json=fake.issue_login("Deleted"))
    assert_response("/api/auth/session", "post", tombstone, 401)


def test_twenty_first_logins_create_one_account_and_one_personal_space(account_client, fake_account_service, db_session):
    bodies = [fake_account_service.issue_login("Concurrent") for _ in range(20)]
    with ThreadPoolExecutor(max_workers=20) as workers:
        responses = list(workers.map(lambda body: account_client.post("/api/auth/session", json=body), bodies))
    for response in responses:
        assert_response("/api/auth/session", "post", response, 201)
    assert len({response.json()["token"] for response in responses}) == 20
    assert db_session.scalar(select(func.count()).select_from(Account)) == 1
    assert db_session.scalar(select(func.count()).select_from(Space).where(Space.kind == "personal")) == 1
    assert db_session.scalar(select(func.count()).select_from(AccountSession)) == 20


@pytest.mark.parametrize("state,missed_query", [("active", False), ("deleted", False), ("active", True)])
def test_first_login_catches_notifications_that_arrive_before_commit(account_client, fake_account_service, state, missed_query):
    client, fake = account_client, fake_account_service
    body = fake.issue_login()
    subject = fake.subject("owner")
    in_flight = Event()
    release = asyncio.Event()

    async def delay_exchange():
        in_flight.set()
        await release.wait()

    fake.before_login_return = delay_exchange
    sync = client.app.state.account_sync
    with ThreadPoolExecutor(max_workers=1) as workers:
        pending = workers.submit(client.post, "/api/auth/session", json=body)
        try:
            assert in_flight.wait(10)
            fake.versions[subject] = {"state": state, **({"session_version": 2} if state == "active" else {})}
            count = len(fake.requests)
            assert_response("/api/internal/account-changed", "post", notice(client, subject, key=NOTIFY_ROLLED_KEY), 202)
            client.portal.call(sync._queue.join)
            assert len(fake.requests) == count
            if missed_query:
                fake.errors[STATUS] = [httpx.Response(500)]
        finally:
            client.portal.call(release.set)
        response = pending.result(10)
    assert_response("/api/auth/session", "post", response, 201)
    headers = bearer(response.json()["token"])
    client.portal.call(sync._queue.join)
    if missed_query:
        assert client.get("/api/account", headers=headers).status_code == 200
        fake.advance(seconds=60)
        client.portal.call(client.app.state.periodic_tick)
    assert status_and_error(client.get("/api/account", headers=headers)) == (401, "session_invalid")
    if state == "deleted":
        with sync.sessions() as db:
            row = db.scalar(select(Account).where(Account.subject == subject))
            assert row.state == "deleted" and row.deleted_seen_at == fake.now()


def test_replay_after_change_with_existing_account_is_rejected(account_client, fake_account_service):
    client, fake = account_client, fake_account_service
    account = login(client, fake)["account"]
    fake.versions[account["account_id"]]["session_version"] = 2
    assert notice(client, account["account_id"]).status_code == 202
    client.portal.call(client.app.state.account_sync._queue.join)
    response = client.post("/api/auth/session", json=fake.issue_login("Owner"))
    assert_response("/api/auth/session", "post", response, 401)


def test_houses_private_keys_before_body_and_rotation(account_client, fake_account_service):
    client, fake = account_client, fake_account_service
    for path in ("/api/internal/households/list", "/api/internal/account-changed"):
        assert_response(path, "post", client.post(path, content=b"{", headers=bearer("wrong")), 401)
    owner = login(client, fake)
    invited = login(client, fake, "Guest")
    room = client.post("/api/spaces", json={"name": "Shared"}, headers=bearer(owner["token"])).json()
    code = client.post(f"/api/spaces/{room['id']}/invites", headers=bearer(owner["token"])).json()
    assert client.post("/api/spaces/join", json=code, headers=bearer(invited["token"])).status_code == 200
    for key in (PET_KEY, PET_ROLLED_KEY):
        response = client.post("/api/internal/households/list", headers=bearer(key),
                               json={"account_id": owner["account"]["account_id"]})
        assert_response("/api/internal/households/list", "post", response, 200)
        (household,) = response.json()["households"]
        assert household["name"] == "Shared"
        assert {member["account_id"] for member in household["members"]} == {
            owner["account"]["account_id"], invited["account"]["account_id"],
        }


def test_local_expiry_and_refresh(account_client, fake_account_service, db_session):
    client, fake = account_client, fake_account_service
    headers = bearer(login(client, fake)["token"])
    old = fake.now()
    fake.advance(minutes=50)
    assert client.get("/api/account", headers=headers).status_code == 200
    session = db_session.scalar(select(AccountSession))
    assert session.last_used_at == old
    fake.advance(minutes=11)
    assert client.get("/api/account", headers=headers).status_code == 200
    db_session.expire_all()
    assert session.last_used_at == fake.now()
    fake.advance(days=30)
    assert status_and_error(client.get("/api/account", headers=headers)) == (401, "session_invalid")


@pytest.mark.parametrize("settings", [
    {"ACCOUNT_SERVICE_URL": ""},
    {"ACCOUNT_SERVICE_URL": "http://secret-config@example.test/?secret-config=true"},
    {"ACCOUNT_SERVICE_ID": "secret-config"},
    {"ACCOUNT_SERVICE_KEY": "secret-config"},
    {"ACCOUNT_NOTIFY_KEYS": "short"},
    {"PET_MANAGER_SERVICE_KEYS": "short"},
    {"ACCOUNT_NOTIFY_KEYS": "a" * 32 + "," + "a" * 32},
])
def test_configuration_rejects_errors_without_values(fake_account_service, monkeypatch, settings):
    for name, value in settings.items():
        monkeypatch.setenv(name, value)
    with pytest.raises(RuntimeError) as exc:
        account_service.configuration()
    assert not any(value and value in str(exc.value) for value in settings.values())


def test_admin_exports_tombstones_and_unpurged_deleted_subjects(account_client, fake_account_service, monkeypatch, capsys):
    from stock_manager import admin

    client, fake = account_client, fake_account_service
    active = login(client, fake, "Active")["account"]
    observed = login(client, fake, "Deleted")["account"]
    tombstone = str(uuid4())
    sessions = client.app.state.account_sessions
    with sessions.begin() as db:
        db.get(Account, observed["id"]).state = "deleted"
        db.add_all([DeletedSubject(subject=tombstone), DeletedSubject(subject=observed["account_id"])])
    monkeypatch.setattr(admin, "SessionLocal", sessions)
    assert admin.main(["deleted-subjects"]) == 0
    output = capsys.readouterr().out.splitlines()
    assert output == sorted([tombstone, observed["account_id"]])
    assert active["account_id"] not in output


def test_legacy_binding_script_preview_and_apply(account_client, fake_account_service, monkeypatch, db_session, capsys):
    from scripts import bind_legacy_member
    from stock_manager.api.models import HouseholdMember

    client, fake = account_client, fake_account_service
    profile = login(client, fake)["account"]
    response = client.post("/api/members", headers=bearer("test-api-token"), json={"name": "Unbound", "color": "#007AFF"})
    assert response.status_code == 201
    member_id = response.json()["id"]
    monkeypatch.setattr(bind_legacy_member, "SessionLocal", client.app.state.account_sessions)
    assert bind_legacy_member.main([]) == 0
    output = capsys.readouterr().out
    assert "Unbound" in output and "Owner" in output and profile["account_id"] not in output
    ids = [str(profile["id"]), str(member_id)]
    assert bind_legacy_member.main(ids) == 0
    assert db_session.get(HouseholdMember, member_id).account_id is None
    assert bind_legacy_member.main(ids + ["--apply"]) == 0
    db_session.expire_all()
    assert db_session.get(HouseholdMember, member_id).account_id == profile["id"]
    assert bind_legacy_member.main(ids + ["--apply"]) == 1


def test_login_unexpected_error_and_duplicate_payload_are_sanitized(account_client, fake_account_service, monkeypatch, caplog):
    client, fake = account_client, fake_account_service
    markers = fake.issue_login()
    fake.errors[REDEEM] = [httpx.Response(200, content=b'{"kind":"login","kind":"confirmation"}')]
    assert_response("/api/auth/session", "post", client.post("/api/auth/session", json=markers), 503)
    from stock_manager.api import account_services

    subject = fake.subject("owner")
    token = uuid4().hex

    def nested_failure():
        raise RuntimeError(f"Server failure involving {subject} and {token}")

    def fail(*args):
        nested_failure()

    monkeypatch.setattr(account_services, "login", fail)
    out = client.post("/api/auth/session", json=markers)
    assert status_and_error(out) == (500, "internal_error")
    assert "Account request failed [RuntimeError]" in caplog.text
    assert re.search(r"test_accounts\.py:\d+:fail -> test_accounts\.py:\d+:nested_failure", caplog.text)
    for marker in (markers["code"], markers["verifier"], subject, token):
        assert marker not in out.text and marker not in caplog.text

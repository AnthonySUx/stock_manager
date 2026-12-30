"""Reconciliation, destructive cleanup safety, and member-confirmation races."""

import asyncio
import re
from concurrent.futures import ThreadPoolExecutor
from threading import Event
from uuid import uuid4

import httpx
import pytest
from sqlalchemy import select

from stock_manager.api import account_sync
from stock_manager.api.models import Account, DeletedSubject, Space
from tests.account_fixture import SERVICE_ID, assert_response, bearer
from tests.test_accounts import REDEEM, STATUS, login, status_and_error


@pytest.mark.parametrize("kind", ["unknown", "empty", "status-500", "closed", "wrong-service", "duplicate"])
def test_inconclusive_status_batches_preserve_sessions_and_data(account_client, fake_account_service, kind):
    client, fake = account_client, fake_account_service
    first, second = [login(client, fake, who) for who in ("First", "Second")]
    subject = first["account"]["account_id"]
    sync = client.app.state.account_sync
    rows = [{"account_id": subject, "state": "deleted"}]
    responses = {
        "empty": httpx.Response(200, json={"service_id": SERVICE_ID, "accounts": []}),
        "status-500": httpx.Response(500),
        "closed": httpx.ReadError("closed"),
        "wrong-service": httpx.Response(200, json={"service_id": str(uuid4()), "accounts": rows}),
        "duplicate": httpx.Response(200, json={"service_id": SERVICE_ID, "accounts": rows * 2}),
    }
    if kind == "unknown":
        fake.versions[subject] = {"state": "unknown"}
    else:
        fake.errors[STATUS] = [responses[kind]]
    assert client.portal.call(sync.poll) == (kind == "unknown")
    for profile in (first, second):
        assert client.get("/api/account", headers=bearer(profile["token"])).status_code == 200
    assert client.get("/api/spaces", headers=bearer(first["token"])).json()[0]["kind"] == "personal"


def test_status_version_regression_and_reappearance_pause_cleanup(account_client, fake_account_service, caplog):
    client, fake = account_client, fake_account_service
    row = login(client, fake, version=3)
    subject, account_id = row["account"]["account_id"], row["account"]["id"]
    token = bearer(row["token"])
    sync = client.app.state.account_sync
    fake.versions[subject] = {"state": "active", "session_version": 2}
    assert client.portal.call(sync.poll)
    assert "went backwards twice" not in caplog.text
    assert client.portal.call(sync.poll)
    assert f"went backwards twice for local account {account_id}" in caplog.text
    assert subject not in caplog.text
    assert client.get("/api/account", headers=token).status_code == 200

    fake.versions[subject] = {"state": "deleted"}
    assert client.portal.call(sync.poll)
    with sync.sessions() as db:
        assert db.get(Account, account_id).deleted_seen_at == fake.now()

    fake.advance(hours=21)
    fake.versions[subject] = {"state": "active", "session_version": 3}
    client.portal.call(sync.clean)
    with sync.sessions() as db:
        account = db.get(Account, account_id)
        assert account.state == "deleted" and account.deleted_seen_at is None
    assert status_and_error(client.get("/api/account", headers=token)) == (401, "session_invalid")
    fake.versions[subject] = {"state": "deleted"}
    client.portal.call(sync.poll)
    fake.advance(hours=20)
    client.portal.call(sync.clean)
    with sync.sessions() as db:
        assert db.get(Account, account_id) is not None
    fake.advance(seconds=1)
    client.portal.call(sync.clean)
    with sync.sessions() as db:
        assert db.get(Account, account_id) is None and db.get(DeletedSubject, subject) is not None


def test_cleanup_guardrail_and_unknown_confirmation_preserve_data(account_client, fake_account_service, caplog):
    client, fake = account_client, fake_account_service
    profiles = [login(client, fake, f"Account {number}") for number in range(5)]
    sync = client.app.state.account_sync
    for profile in profiles[:4]:
        fake.versions[profile["account"]["account_id"]] = {"state": "deleted"}
    client.portal.call(sync.poll)
    fake.advance(hours=21)
    client.portal.call(sync.clean)
    assert "too many accounts" in caplog.text
    with sync.sessions() as db:
        assert len(db.scalars(select(Account.id)).all()) == 5
        assert len(db.scalars(select(Space.id).where(Space.kind == "personal")).all()) == 5
    subject = profiles[0]["account"]["account_id"]
    for profile in profiles[1:4]:
        fake.versions[profile["account"]["account_id"]] = {"state": "unknown"}
    fake.errors[STATUS] = [httpx.Response(500)]
    client.portal.call(sync.clean)
    with sync.sessions() as db:
        assert db.get(DeletedSubject, subject) is None
    client.portal.call(sync.clean)
    with sync.sessions() as db:
        assert db.get(DeletedSubject, subject) is not None
        assert all(db.get(Account, profile["account"]["id"]) is not None for profile in profiles[1:])


def test_cleanup_failure_rolls_back_and_later_cleanup_finishes(
    account_client, fake_account_service, monkeypatch, caplog,
):
    client, fake = account_client, fake_account_service
    first, second = [login(client, fake, who) for who in ("First", "Second")]
    sync = client.app.state.account_sync
    for profile in (first, second):
        fake.versions[profile["account"]["account_id"]] = {"state": "deleted"}
    client.portal.call(sync.poll)
    fake.advance(hours=21)
    original = account_sync._erase_account
    subject, token = first["account"]["account_id"], first["token"]

    def fail_one(db, account, now):
        hashes = original(db, account, now)
        if account.id == first["account"]["id"]:
            raise RuntimeError(f"Simulated rollback for {subject} and {token}")
        return hashes

    monkeypatch.setattr(account_sync, "_erase_account", fail_one)
    client.portal.call(sync.clean)
    assert "Account cleanup failed [RuntimeError]" in caplog.text
    assert re.search(r"test_account_sync\.py:\d+:fail_one", caplog.text)
    assert subject not in caplog.text and token not in caplog.text
    with sync.sessions() as db:
        assert db.get(Account, first["account"]["id"]) is not None
        assert db.get(DeletedSubject, first["account"]["account_id"]) is None
        assert db.get(Account, second["account"]["id"]) is None
        assert db.get(DeletedSubject, second["account"]["account_id"]) is not None
    monkeypatch.setattr(account_sync, "_erase_account", original)
    fake.advance(days=1)
    client.portal.call(sync.clean)
    with sync.sessions() as db:
        assert db.get(DeletedSubject, first["account"]["account_id"]) is not None


def test_monitor_grace_and_local_requests_during_outage(account_client, fake_account_service):
    client, fake = account_client, fake_account_service
    row = login(client, fake)
    headers = bearer(row["token"])
    space_id = client.get("/api/spaces", headers=headers).json()[0]["id"]
    assert_response("/api/health/account-sync", "get", client.get("/api/health/account-sync"), 200)
    fake.advance(minutes=10)
    assert_response("/api/health/account-sync", "get", client.get("/api/health/account-sync"), 200)
    fake.advance(seconds=1)
    fake.errors[STATUS] = [httpx.ConnectError("offline")]
    assert not client.portal.call(client.app.state.account_sync.poll)
    assert_response("/api/health/account-sync", "get", client.get("/api/health/account-sync"), 503)
    assert client.get("/api/health").status_code == 200
    assert client.get("/api/items", headers=headers | {"X-Space-Id": str(space_id)}).status_code == 200
    assert client.post("/api/restock", headers=headers | {"X-Space-Id": str(space_id)},
                       json={"name": "Local write"}).status_code == 201


def _joined_household(client, fake):
    owner, guest = [login(client, fake, who) for who in ("Owner", "Guest")]
    owner_auth, guest_auth = bearer(owner["token"]), bearer(guest["token"])
    room = client.post("/api/spaces", headers=owner_auth, json={"name": "Shared"}).json()["id"]
    invitation = client.post(f"/api/spaces/{room}/invites", headers=owner_auth).json()
    guest_member = client.post("/api/spaces/join", headers=guest_auth, json=invitation).json()["member_id"]
    return owner, owner_auth, guest_auth, room, guest_member


def test_remove_member_accepts_uppercase_idempotency_key(account_client, fake_account_service):
    client, fake = account_client, fake_account_service
    owner, auth, guest, room, member = _joined_household(client, fake)
    headers = auth | fake.confirm(owner["account"]["account_id"], room, member)
    request_id = "3d67cd5e-d28c-408c-a91f-f3cb78be833c"
    headers["Idempotency-Key"] = request_id.upper()
    assert client.delete(f"/api/spaces/{room}/members/{member}", headers=headers).status_code == 204
    assert [body["redemption_id"] for path, body in fake.requests if path == REDEEM
            and body["kind"] == "confirmation"] == [request_id]
    assert len(client.get("/api/spaces", headers=guest).json()) == 1


@pytest.mark.parametrize("mismatch", ["subject", "space", "member", "action", "kind", "service", "expired", "offline"])
def test_member_confirmation_matches_every_binding(account_client, fake_account_service, db_engine, mismatch):
    client, fake = account_client, fake_account_service
    owner, auth, guest, room, member = _joined_household(client, fake)
    subject = owner["account"]["account_id"]
    options = {
        "subject": {"account_id": str(uuid4())},
        "space": {"resource": {"space_id": room + 1, "member_id": member}},
        "member": {"resource": {"space_id": room, "member_id": member + 1}},
        "action": {"action": "other.action"},
        "kind": {"kind": "login"},
        "service": {"service_id": str(uuid4())},
    }
    path = f"/api/spaces/{room}/members/{member}"
    headers = auth | fake.confirm(subject, room, member, **options.get(mismatch, {}))
    if mismatch == "expired":
        fake.confirmations.pop(headers["X-Action-Confirmation"])
    if mismatch == "offline":
        fake.errors[REDEEM] = [httpx.Response(503)]

    async def assert_connection_released():
        assert db_engine.pool.checkedout() == 0

    fake.before_confirmation_return = assert_connection_released
    assert status_and_error(client.delete(path, headers=headers)) == (
        (503, "account_service_unavailable") if mismatch == "offline" else (403, "confirmation_invalid")
    )
    assert len(client.get("/api/spaces", headers=guest).json()) == 2
    valid = auth | fake.confirm(subject, room, member)
    assert client.delete(path, headers=valid).status_code == 204
    assert status_and_error(client.delete(path, headers=valid)) == (404, "space_not_found")


def test_member_permission_revalidated_after_redemption(account_client, fake_account_service):
    client, fake = account_client, fake_account_service
    owner, auth, guest, room, member = _joined_household(client, fake)
    entered = Event()
    resume = asyncio.Event()

    async def delay():
        entered.set()
        await resume.wait()

    fake.before_confirmation_return = delay
    headers = auth | fake.confirm(owner["account"]["account_id"], room, member)
    with ThreadPoolExecutor(max_workers=1) as executor:
        pending = executor.submit(client.delete, f"/api/spaces/{room}/members/{member}", headers=headers)
        try:
            assert entered.wait(5)
            assert client.post(f"/api/spaces/{room}/leave", headers=auth).status_code == 204
        finally:
            client.portal.call(resume.set)
        assert status_and_error(pending.result(5)) == (404, "space_not_found")
    assert len(client.get("/api/spaces", headers=guest).json()) == 2

"""Exercise local writes and reconciliation together on independent DB connections."""

from concurrent.futures import ThreadPoolExecutor
from threading import Barrier, Event

import pytest
from sqlalchemy import event, select

from stock_manager.api.models import Account, DeletedSubject, HouseholdMember, Space
from tests.account_fixture import assert_response, bearer
from tests.test_accounts import login


def test_account_and_household_workflows_interleave_without_deadlocks(
    account_client, fake_account_service, db_engine,
):
    client, upstream = account_client, fake_account_service
    profiles = {
        name: login(client, upstream, name)
        for name in ("Owner", "Leaving", "Removing", "Deleted", "Joining")
    }
    auth = {name: bearer(profile["token"]) for name, profile in profiles.items()}
    room = client.post("/api/spaces", headers=auth["Owner"], json={"name": "Concurrent household"})
    assert room.status_code == 201
    space_id = room.json()["id"]
    invite_path = f"/api/spaces/{space_id}/invites"
    member_ids = {}

    def make_invite():
        result = client.post(invite_path, headers=auth["Owner"])
        assert result.status_code == 201
        return result.json()

    for name in ("Leaving", "Removing", "Deleted"):
        result = client.post("/api/spaces/join", headers=auth[name], json=make_invite())
        assert result.status_code == 200
        member_ids[name] = result.json()["member_id"]

    pending_invite = make_invite()
    login_body = upstream.issue_login("Logging In")
    confirmation = upstream.confirm(
        profiles["Owner"]["account"]["account_id"], space_id, member_ids["Removing"],
    )
    deleted = profiles["Deleted"]["account"]
    upstream.versions[deleted["account_id"]] = {"state": "deleted"}
    sync = client.app.state.account_sync
    assert client.portal.call(sync.poll)
    upstream.advance(hours=21)

    operations = {
        "login": lambda: client.post("/api/auth/session", json=login_body),
        "sync": lambda: client.portal.call(sync.poll),
        "cleanup": lambda: client.portal.call(sync.clean),
        "invite": lambda: client.post(invite_path, headers=auth["Owner"]),
        "join": lambda: client.post("/api/spaces/join", headers=auth["Joining"], json=pending_invite),
        "leave": lambda: client.post(f"/api/spaces/{space_id}/leave", headers=auth["Leaving"]),
        "remove": lambda: client.delete(
            f"/api/spaces/{space_id}/members/{member_ids['Removing']}",
            headers=auth["Owner"] | confirmation,
        ),
    }
    start = Barrier(len(operations), timeout=15)
    database_errors = []

    def record_error(context):
        database_errors.append(context.original_exception.args[:1])

    def invoke(operation):
        start.wait()
        return operation()

    event.listen(db_engine, "handle_error", record_error)
    try:
        with ThreadPoolExecutor(max_workers=len(operations)) as executor:
            pending = {name: executor.submit(invoke, action) for name, action in operations.items()}
            results = {name: future.result(timeout=35) for name, future in pending.items()}
    finally:
        event.remove(db_engine, "handle_error", record_error)

    assert_response("/api/auth/session", "post", results["login"], 201)
    assert results["sync"] is True
    assert results["invite"].status_code == 201
    assert results["join"].status_code == 200
    assert results["leave"].status_code == 204
    assert results["remove"].status_code == 204
    assert (1213,) not in database_errors
    with sync.sessions() as db:
        assert db.get(Account, deleted["id"]) is None
        assert db.get(DeletedSubject, deleted["account_id"]) is not None
        assert db.get(Space, space_id) is not None
        survivors = set(db.scalars(select(HouseholdMember.account_id).where(
            HouseholdMember.space_id == space_id, HouseholdMember.archived_at.is_(None),
        )))
        assert survivors == {profiles[name]["account"]["id"] for name in ("Owner", "Joining")}



def test_mysql_cleanup_locks_archive_only_space_before_archived_member(
    account_client, fake_account_service, db_engine,
):
    if db_engine.dialect.name != "mysql":
        pytest.skip("Requires InnoDB row and index locking")

    client, upstream = account_client, fake_account_service
    removed = login(client, upstream, "Removed creator")
    survivor = login(client, upstream, "Surviving member")
    owner_auth = bearer(removed["token"])
    room = client.post("/api/spaces", headers=owner_auth, json={"name": "Archive-only cleanup room"})
    assert room.status_code == 201
    space_id = room.json()["id"]
    archived_id = room.json()["member_id"]
    invite = client.post(f"/api/spaces/{space_id}/invites", headers=owner_auth)
    assert invite.status_code == 201
    joined = client.post("/api/spaces/join", headers=bearer(survivor["token"]), json=invite.json())
    assert joined.status_code == 200

    sync = client.app.state.account_sync
    account = removed["account"]
    with sync.sessions() as db:
        # Historical legacy archive retained the linked account and space owner fields.
        db.get(HouseholdMember, archived_id).archived_at = upstream.now()
        db.commit()
    upstream.versions[account["account_id"]] = {"state": "deleted"}
    assert client.portal.call(sync.poll)
    upstream.advance(hours=21)

    began_space_lock = Event()
    database_errors = []
    cleanup_connections = []

    def observe_cleanup(connection, _cursor, statement, parameters, _context, _executemany):
        sql = " ".join(statement.lower().split())
        values = parameters.values() if isinstance(parameters, dict) else parameters
        current_lock = "from spaces" in sql and "for update" in sql and space_id in values
        legacy_lock = sql.startswith("update spaces") and account["id"] in values
        if (current_lock or legacy_lock) and not began_space_lock.is_set():
            cleanup_connections.append(connection.connection.driver_connection.thread_id())
            began_space_lock.set()

    def record_error(context):
        database_errors.append(context.original_exception.args[:1])

    event.listen(db_engine, "handle_error", record_error)
    try:
        with ThreadPoolExecutor(max_workers=1) as executor:
            with db_engine.begin() as other:
                other.execute(select(Space.id).where(Space.id == space_id).with_for_update()).one()
                other_id = other.connection.driver_connection.thread_id()
                event.listen(db_engine, "before_cursor_execute", observe_cleanup)
                try:
                    cleanup = executor.submit(client.portal.call, sync.clean)
                    assert began_space_lock.wait(10), "Cleanup never tried to lock the shared space"
                    # A concurrent room operation owns space before it reads member rows.
                    other.execute(
                        select(HouseholdMember.id).where(HouseholdMember.id == archived_id).with_for_update()
                    ).one()
                finally:
                    event.remove(db_engine, "before_cursor_execute", observe_cleanup)
            cleanup.result(timeout=15)
    finally:
        event.remove(db_engine, "handle_error", record_error)

    assert cleanup_connections and cleanup_connections[0] != other_id
    assert (1213,) not in database_errors
    with sync.sessions() as db:
        assert db.get(DeletedSubject, account["account_id"]) is not None
        assert db.get(Account, account["id"]) is None
        assert db.get(HouseholdMember, archived_id).account_id is None
        assert db.get(Space, space_id) is not None
        assert db.get(HouseholdMember, joined.json()["member_id"]).account_id == survivor["account"]["id"]


def test_mysql_claim_cannot_be_archived_using_cached_unlinked_member(
    account_client, fake_account_service, db_engine,
):
    if db_engine.dialect.name != "mysql":
        pytest.skip("Requires competing requests at MySQL READ COMMITTED isolation")

    client = account_client
    legacy = bearer("test-api-token")
    session = bearer(login(client, fake_account_service)["token"])
    member = client.post("/api/members", headers=legacy, json={"name": "Claimable", "color": "#007AFF"})
    assert member.status_code == 201
    member_id = member.json()["id"]
    archive_lock = Event()
    claimed = Event()

    def pause_archive(_conn, _cursor, statement, _parameters, _context, _executemany):
        sql = " ".join(statement.lower().split())
        if "from household_members" in sql and sql.endswith("for update") and not archive_lock.is_set():
            archive_lock.set()
            assert claimed.wait(10)

    event.listen(db_engine, "before_cursor_execute", pause_archive)
    try:
        with ThreadPoolExecutor(max_workers=1) as executor:
            archive = executor.submit(
                client.post, f"/api/members/{member_id}/archive", headers=legacy | {"X-Member-Id": str(member_id)},
            )
            try:
                assert archive_lock.wait(10)
                result = client.post(
                    "/api/spaces/claim-legacy", headers=session,
                    json={"api_token": "test-api-token", "member_id": member_id},
                )
                assert result.status_code == 200
            finally:
                claimed.set()
            rejected = archive.result(timeout=15)
    finally:
        event.remove(db_engine, "before_cursor_execute", pause_archive)
    assert (rejected.status_code, rejected.json()["code"]) == (403, "removal_not_allowed")
    with client.app.state.account_sync.sessions() as db:
        linked = db.get(HouseholdMember, member_id)
        assert linked.account_id is not None
        assert linked.archived_at is None

"""Session-only space lifecycle and separation from the legacy member API."""

from datetime import timedelta

import pytest
from sqlalchemy import select

from stock_manager.api import space_services
from stock_manager.api.models import ActivityLog, HouseholdMember, Space, SpaceInvite, utcnow
from tests.test_accounts import bearer, credentials, register


@pytest.fixture
def people(client):
    keys = credentials()
    profiles = {}
    for name in ("Owner", "First", "Second", "Outsider"):
        token = register(client, f"{name.lower()}@example.test", display_name=name, **keys).json()["token"]
        profiles[name] = bearer(token)
    return profiles, keys


def _create(client, auth, name="Shared"):
    result = client.post("/api/spaces", headers=auth, json={"name": name})
    assert result.status_code == 201
    return result.json()["id"]


def _invite(client, auth, space_id):
    result = client.post(f"/api/spaces/{space_id}/invites", headers=auth)
    assert result.status_code == 201
    return result.json()["code"]


def _join(client, auth, code):
    return client.post("/api/spaces/join", headers=auth, json={"code": code})


def test_personal_space_and_legacy_members_are_separate(client, db_session):
    name = "A display name that is longer than the legacy member field"
    session = bearer(register(client, display_name=name).json()["token"])
    personal, = client.get("/api/spaces", headers=session).json()
    assert personal == {"id": personal["id"], "kind": "personal", "name": name, "member_count": 1, "can_remove": False}
    member = db_session.scalar(select(HouseholdMember).where(HouseholdMember.space_id == personal["id"]))
    assert (member.name, member.color, member.joined_at is not None) == (name, "#007AFF", True)

    for suffix in ("invites", "leave"):
        response = client.post(f"/api/spaces/{personal['id']}/{suffix}", headers=session)
        assert response.status_code == 409 and response.json()["code"] == "personal_space_locked"
    for method, path in (("GET", "/api/spaces"), ("POST", f"/api/spaces/{personal['id']}/leave")):
        assert client.request(method, path).status_code == 401

    assert client.get("/api/members").json() == []
    assert client.get("/api/items", headers={"X-Member-Id": str(member.id)}).status_code == 200
    legacy_result = client.post("/api/members", headers={"X-Member-Id": str(member.id)}, json={"name": "Legacy", "color": "#123456"})
    assert legacy_result.status_code == 422 and legacy_result.json()["code"] == "member_invalid"


def test_invitation_join_expiry_and_nonmember_denial(client, db_session, people, monkeypatch):
    profiles, keys = people
    owner = profiles["Owner"]
    outsider = profiles["Outsider"]
    space_id = _create(client, owner)
    for method, path, body in (
        ("PATCH", f"/api/spaces/{space_id}", {"name": "Denied"}),
        ("POST", f"/api/spaces/{space_id}/invites", None),
        ("POST", f"/api/spaces/{space_id}/leave", None),
        ("DELETE", f"/api/spaces/{space_id}/members/1", {"auth_key": keys["auth_key"]}),
    ):
        refused = client.request(method, path, headers=outsider, json=body)
        assert refused.status_code == 404 and refused.json()["code"] == "space_not_found"

    code = _invite(client, owner, space_id)
    row = db_session.scalar(select(SpaceInvite))
    assert len(code) == 8 and set(code).isdisjoint("0O1I")
    assert row.code_hash == space_services._invite_hash(code) and code != row.code_hash
    joined = _join(client, profiles["First"], code.lower())
    assert joined.status_code == 200 and joined.json()["member_count"] == 2 and not joined.json()["can_remove"]
    replay = _join(client, outsider, code)
    assert replay.status_code == 422 and replay.json()["code"] == "invite_invalid"
    rename = client.patch(f"/api/spaces/{space_id}", headers=profiles["First"], json={"name": "Member renamed"})
    assert rename.status_code == 200 and rename.json()["name"] == "Member renamed"

    spare = _invite(client, profiles["First"], space_id)
    duplicate = _join(client, profiles["First"], spare)
    assert duplicate.status_code == 409 and duplicate.json()["code"] == "already_member"
    assert client.patch("/api/account", headers=outsider, json={"display_name": "Ｆｉｒｓｔ"}).status_code == 200
    collision = _join(client, outsider, spare)
    assert collision.status_code == 422 and collision.json()["code"] == "member_name_taken"
    assert _create(client, outsider) != space_id

    now = utcnow() + timedelta(days=7, seconds=1)
    monkeypatch.setattr(space_services, "utcnow", lambda: now)
    expired = _join(client, outsider, spare)
    assert expired.status_code == 422 and expired.json()["code"] == "invite_invalid"


@pytest.mark.parametrize("delete_account", [False, True])
def test_shared_space_transfers_removal_right_and_deletes_last_membership(client, db_session, people, delete_account):
    profiles, keys = people
    owner, first, second = [profiles[name] for name in ("Owner", "First", "Second")]
    space_id = _create(client, owner)
    for auth in (first, second):
        assert _join(client, auth, _invite(client, owner, space_id)).status_code == 200

    by_name = {m.name: m.id for m in db_session.scalars(space_services.active_members(space_id))}
    remove_second = f"/api/spaces/{space_id}/members/{by_name['Second']}"
    key_body = {"auth_key": keys["auth_key"]}
    assert client.request("DELETE", remove_second, headers=first, json=key_body).json()["code"] == "removal_not_allowed"
    remove_self = f"/api/spaces/{space_id}/members/{by_name['Owner']}"
    assert client.request("DELETE", remove_self, headers=owner, json=key_body).json()["code"] == "removal_not_allowed"

    personal_id = next(row["id"] for row in client.get("/api/spaces", headers=owner).json() if row["kind"] == "personal")
    if delete_account:
        assert client.request("DELETE", "/api/account", headers=owner, json=key_body).status_code == 204
        assert db_session.get(Space, personal_id) is None
        assert client.get("/api/account", headers=owner).status_code == 401
    else:
        assert client.post(f"/api/spaces/{space_id}/leave", headers=owner).status_code == 204
        assert db_session.get(Space, personal_id) is not None

    space = next(row for row in client.get("/api/spaces", headers=first).json() if row["id"] == space_id)
    assert space["can_remove"] and space["member_count"] == 2
    denied = client.request("DELETE", remove_second, headers=first, json={"auth_key": "malformed"})
    assert denied.status_code == 422 and denied.json()["code"] == "auth_key_invalid"
    assert client.request("DELETE", remove_second, headers=first, json=key_body).status_code == 204
    archived = db_session.get(HouseholdMember, by_name["Second"])
    assert archived.name == "Second" and archived.archived and archived.account_id is None
    assert client.post(f"/api/spaces/{space_id}/leave", headers=second).status_code == 404

    _invite(client, first, space_id)
    assert client.post(f"/api/spaces/{space_id}/leave", headers=first).status_code == 204
    assert db_session.get(Space, space_id) is None
    assert not list(db_session.scalars(select(HouseholdMember).where(HouseholdMember.space_id == space_id)))
    assert not list(db_session.scalars(select(SpaceInvite).where(SpaceInvite.space_id == space_id)))
    assert db_session.scalar(select(ActivityLog).where(ActivityLog.action == "space.remove")).entity_id == str(space_id)
    assert not client.get("/api/activity", params={"entity_type": "space"}).json()["items"]

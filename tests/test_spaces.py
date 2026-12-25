"""Session-only space lifecycle and separation from the legacy member API."""

from datetime import timedelta

import pytest
from sqlalchemy import select

from stock_manager.api import space_services
from stock_manager.api.category_services import get_category_by_slug
from stock_manager.api.members import MEMBER_NAME_MAX_LENGTH
from stock_manager.api.models import ActivityLog, HouseholdMember, Space, SpaceInvite, utcnow
from stock_manager.api.space_scope import use_space
from tests.helpers import make_item_create_payload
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
    name = "名" * MEMBER_NAME_MAX_LENGTH
    session = bearer(register(client, display_name=name).json()["token"])
    personal, = client.get("/api/spaces", headers=session).json()
    member = db_session.scalar(select(HouseholdMember).where(HouseholdMember.space_id == personal["id"]).execution_options(space_bypass=True))
    assert personal == {
        "id": personal["id"], "kind": "personal", "name": name, "member_id": member.id,
        "member_count": 1, "can_remove": False,
    }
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
    created = client.post("/api/spaces", headers=owner, json={"name": "Shared"})
    assert created.status_code == 201
    space_id = created.json()["id"]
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
    guest = profiles["First"]
    joined = _join(client, guest, code.lower())
    assert joined.status_code == 200 and joined.json()["member_count"] == 2 and not joined.json()["can_remove"]
    member_ids = []
    for headers, response in ((owner, created), (guest, joined)):
        account_id = client.get("/api/account", headers=headers).json()["id"]
        member = db_session.scalar(space_services.active_members(space_id).where(
            HouseholdMember.account_id == account_id,
        ).execution_options(space_bypass=True))
        listed = next(space for space in client.get("/api/spaces", headers=headers).json() if space["id"] == space_id)
        assert response.json()["member_id"] == listed["member_id"] == member.id
        member_ids.append(member.id)
    assert member_ids[0] != member_ids[1]
    replay = _join(client, outsider, code)
    assert replay.status_code == 422 and replay.json()["code"] == "invite_invalid"
    rename = client.patch(f"/api/spaces/{space_id}", headers=guest, json={"name": "Member renamed"})
    assert rename.status_code == 200 and rename.json()["name"] == "Member renamed"
    assert rename.json()["member_id"] == joined.json()["member_id"]

    spare = _invite(client, profiles["First"], space_id)
    duplicate = _join(client, profiles["First"], spare)
    assert duplicate.status_code == 409 and duplicate.json()["code"] == "already_member"
    assert client.patch("/api/account", headers=outsider, json={"display_name": "Ｆｉｒｓｔ"}).status_code == 200
    collision = _join(client, outsider, _invite(client, owner, space_id))
    assert collision.status_code == 200
    names = db_session.scalars(space_services.active_members(space_id).execution_options(space_bypass=True)).all()
    assert "Ｆｉｒｓｔ（2）" in {row.name for row in names}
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

    by_name = {m.name: m.id for m in db_session.scalars(space_services.active_members(space_id).execution_options(space_bypass=True))}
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
    archived = db_session.scalar(select(HouseholdMember).where(
        HouseholdMember.id == by_name["Second"],
    ).execution_options(space_bypass=True))
    assert archived.name == "Second" and archived.archived and archived.account_id is None
    assert client.post(f"/api/spaces/{space_id}/leave", headers=second).status_code == 404

    removal = select(ActivityLog).execution_options(space_bypass=True).where(
        ActivityLog.action == "space.remove", ActivityLog.space_id == space_id,
    )
    assert db_session.scalar(removal).entity_id == str(space_id)
    _invite(client, first, space_id)
    assert client.post(f"/api/spaces/{space_id}/leave", headers=first).status_code == 204
    assert db_session.get(Space, space_id) is None
    assert not list(db_session.scalars(select(HouseholdMember).where(HouseholdMember.space_id == space_id).execution_options(space_bypass=True)))
    assert not list(db_session.scalars(select(SpaceInvite).where(SpaceInvite.space_id == space_id)))
    assert not list(db_session.scalars(select(ActivityLog).where(
        ActivityLog.space_id == space_id,
    ).execution_options(space_bypass=True)))
    assert not client.get("/api/activity", params={"entity_type": "space"}).json()["items"]


@pytest.mark.parametrize("display_name", ["妈妈", "名" * MEMBER_NAME_MAX_LENGTH])
def test_join_suffix_is_unique_and_fits_member_name_limit(client, db_session, display_name):
    keys = credentials()
    owner = bearer(register(client, "owner@example.test", display_name=display_name, **keys).json()["token"])
    space_id = _create(client, owner)
    for index in range(2):
        guest = bearer(register(
            client, f"guest{index}@example.test", display_name=display_name, **keys,
        ).json()["token"])
        assert _join(client, guest, _invite(client, owner, space_id)).status_code == 200

    members = list(db_session.scalars(
        space_services.active_members(space_id).order_by(HouseholdMember.position)
        .execution_options(space_bypass=True),
    ))
    assert [member.name for member in members] == [
        display_name,
        display_name[:MEMBER_NAME_MAX_LENGTH - len("（2）")] + "（2）",
        display_name[:MEMBER_NAME_MAX_LENGTH - len("（3）")] + "（3）",
    ]
    assert all(len(member.name) <= MEMBER_NAME_MAX_LENGTH for member in members)


@pytest.mark.parametrize("delete_account", [False, True])
def test_last_linked_legacy_member_does_not_delete_space(client, db_session, delete_account):
    keys = credentials()
    owner = bearer(register(client, **keys).json()["token"])
    owner_id = client.get("/api/account", headers=owner).json()["id"]
    legacy = db_session.scalar(select(Space).where(Space.legacy.is_(True)))
    space_id = legacy.id
    member_ids = []
    for name in ("Linked profile", "Unclaimed profile"):
        member = client.post("/api/members", json={"name": name, "color": "#007AFF"})
        assert member.status_code == 201
        member_ids.append(member.json()["id"])
    linked = db_session.get(HouseholdMember, member_ids[0])
    linked.account_id = owner_id
    linked.joined_at = utcnow()
    legacy.remover_account_id = owner_id
    db_session.commit()

    old_headers = {"X-Member-Id": str(member_ids[1])}
    category = get_category_by_slug(db_session, "vegetables")
    data = make_item_create_payload(name="Preserved legacy stock", category_id=category.id)
    item = client.post("/api/items", headers=old_headers, json=data)
    assert item.status_code == 201
    item_id = item.json()["id"]

    if delete_account:
        result = client.request("DELETE", "/api/account", headers=owner, json={"auth_key": keys["auth_key"]})
    else:
        result = client.post(f"/api/spaces/{space_id}/leave", headers=owner)
    assert result.status_code == 204
    assert db_session.get(Space, space_id).remover_account_id is None
    assert db_session.get(HouseholdMember, member_ids[0]).archived
    assert [member["id"] for member in client.get("/api/members", headers=old_headers).json()] == [member_ids[1]]
    stock = client.get(f"/api/items/{item_id}", headers=old_headers)
    assert stock.status_code == 200 and stock.json()["name"] == "Preserved legacy stock"


def test_pet_member_list_returns_only_linked_active_profiles_in_order(client, db_session, people):
    profiles, keys = people
    owner, first, second, outsider = profiles.values()
    space_id = _create(client, owner)
    path = f"/api/spaces/{space_id}/members"
    for auth in (first, second, outsider):
        assert _join(client, auth, _invite(client, owner, space_id)).status_code == 200

    members = {
        member.name: member for member in db_session.scalars(
            space_services.active_members(space_id).execution_options(space_bypass=True),
        )
    }
    removed = members["Outsider"].id
    removed_account = members["Outsider"].account_id
    assert client.request(
        "DELETE", f"{path}/{removed}", headers=owner, json={"auth_key": keys["auth_key"]},
    ).status_code == 204

    with use_space(db_session, space_id):
        members["Owner"].position = 6
        members["First"].position = members["Second"].position = 3
        members["Second"].color = "#FF9500"
        members["Outsider"].account_id = removed_account
        db_session.add(HouseholdMember(name="Unlinked", color="#123456", position=0))
        db_session.commit()

        expected = [
            {"account_id": members[name].account_id, "name": name, "color": members[name].color}
            for name in ("First", "Second", "Owner")
        ]
    response = client.get(path, headers=first)
    assert response.status_code == 200
    assert response.json() == expected
    denied = client.get(path, headers=outsider)
    assert denied.status_code == 404
    assert denied.json() == {"code": "space_not_found", "params": {}, "detail": "Space not found"}


def test_pet_member_list_requires_session_and_visible_space(client, people):
    profiles, _ = people
    owner, outsider = profiles["Owner"], profiles["Outsider"]
    space_id = _create(client, owner)
    path = f"/api/spaces/{space_id}/members"
    unauthenticated = client.get(path)
    assert unauthenticated.status_code == 401
    assert unauthenticated.json() == {
        "code": "session_invalid", "params": {}, "detail": "Missing, invalid or expired session",
    }
    assert client.get(path, headers=outsider).status_code == 404

    for unavailable in (2147483647, 2147483648, 10**80, 0, -1):
        denied = client.get(f"/api/spaces/{unavailable}/members", headers=owner)
        assert denied.status_code == 404
        assert denied.json() == {"code": "space_not_found", "params": {}, "detail": "Space not found"}

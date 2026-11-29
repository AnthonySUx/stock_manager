"""Household member profiles, actor headers, and PINs."""

import pytest
from fastapi import Depends

from stock_manager.api.main import create_app
from stock_manager.api.members import optional_member, require_member
from stock_manager.api.models import HouseholdMember
from tests.conftest import _test_client


def _create(client, name="Alice", color="#aa01ff"):
    response = client.post("/api/members", json={"name": name, "color": color})
    assert response.status_code == 201, response.text
    return response.json()


def test_member_crud_normalizes_names_and_colors(client):
    alice = _create(client, "  Alice  ")
    bob = _create(client, "Bob")
    assert (alice["name"], alice["color"], alice["has_pin"]) == ("Alice", "#AA01FF", False)
    assert alice["position"] < bob["position"]

    duplicate = client.post("/api/members", json={"name": "ＡＬＩＣＥ", "color": "#123456"})
    assert (duplicate.status_code, duplicate.json()["code"]) == (422, "member_name_taken")
    bob_path = f"/api/members/{bob['id']}"
    assert client.patch(bob_path, json={"name": "alice"}).json()["code"] == "member_name_taken"
    updated = client.patch(bob_path, json={"name": "Bobby", "position": -1, "color": "#123abc"})
    assert updated.status_code == 200
    assert updated.json()["color"] == "#123ABC"
    assert [m["name"] for m in client.get("/api/members").json()] == ["Bobby", "Alice"]

    archived = client.post(f"{bob_path}/archive")
    assert archived.status_code == 200
    assert archived.json()["archived"] is True
    assert client.post(f"{bob_path}/archive").json() == archived.json()
    assert client.patch(bob_path, json={"color": "#222222"}).json()["code"] == "member_invalid"
    assert client.get("/api/members").json() == [alice]
    assert client.get("/api/members?include_archived=true").json() == [archived.json(), alice]
    assert _create(client, "bobby")["id"] != bob["id"]


@pytest.fixture
def actor_client(db_session, monkeypatch):
    app = create_app()

    @app.get("/optional")
    def optional(member=Depends(optional_member)):
        return {"id": member.id if member else None}

    @app.get("/required")
    def required(member=Depends(require_member)):
        return {"id": member.id}

    yield from _test_client(app, db_session, monkeypatch)


def test_actor_headers(actor_client):
    client = actor_client
    member = _create(client)
    member_id = member["id"]
    assert client.get("/optional").json() == {"id": None}
    missing = client.get("/required")
    assert (missing.status_code, missing.json()["code"]) == (422, "member_required")
    headers = {"X-Member-Id": str(member_id)}
    assert client.get("/required", headers=headers).json() == {"id": member_id}
    for value in ("0", "-1", "1.0", "9999", "9" * 25, ""):
        invalid = client.get("/optional", headers={"X-Member-Id": value})
        assert (invalid.status_code, invalid.json()["code"]) == (422, "member_invalid")
    client.post(f"/api/members/{member_id}/archive")
    assert client.get("/required", headers=headers).json()["code"] == "member_invalid"


def test_pin_lifecycle_and_validation(client, db_session):
    member = _create(client)
    path = f"/api/members/{member['id']}"
    pin = f"{path}/pin"
    verify = f"{path}/verify-pin"
    assert client.post(verify, json={"pin": "1234"}).json()["code"] == "pin_not_set"
    invalid = client.put(pin, json={"pin": "secret"})
    assert invalid.status_code == 422
    assert "secret" not in invalid.text

    response = client.put(pin, json={"pin": "1234"})
    assert response.status_code == 200
    assert response.json()["has_pin"] is True
    assert "pin_hash" not in response.json()
    stored = db_session.get(HouseholdMember, member["id"]).pin_hash.split("$")
    assert stored[:2] == ["pbkdf2_sha256", "200000"]
    assert len(bytes.fromhex(stored[2])) == 16
    assert len(bytes.fromhex(stored[3])) == 32
    assert client.post(verify, json={"pin": "1234"}).status_code == 204
    assert client.post(verify, json={"pin": "0000"}).json()["code"] == "pin_incorrect"
    assert client.put(pin, json={"pin": "5678"}).status_code == 422
    assert client.put(pin, json={"pin": "5678", "current_pin": "1234"}).status_code == 200
    assert client.post(verify, json={"pin": "5678"}).status_code == 204

    for body in ({}, {"current_pin": "5678", "force": True}):
        response = client.request("DELETE", pin, json=body)
        assert response.status_code == 422
        assert "5678" not in response.text
    assert client.request("DELETE", pin, json={"current_pin": "5678"}).json()["has_pin"] is False
    assert client.request("DELETE", pin, json={"force": True}).json()["code"] == "pin_not_set"
    assert client.put(pin, json={"pin": "5678"}).status_code == 200
    assert client.request("DELETE", pin, json={"force": True}).json()["has_pin"] is False
    assert "pin_hash" not in client.get("/api/members").json()[0]

    client.post(f"{path}/archive")
    for method, url, body in (
        ("PUT", pin, {"pin": "5678"}),
        ("DELETE", pin, {"force": True}),
        ("POST", verify, {"pin": "5678"}),
    ):
        response = client.request(method, url, json=body)
        assert (response.status_code, response.json()["code"]) == (422, "member_invalid")


def test_pin_lock_is_shared_and_expires_from_earliest_failure(client):
    alice = _create(client)
    bob = _create(client, "Bob")
    pin = f"/api/members/{alice['id']}/pin"
    verify = f"/api/members/{alice['id']}/verify-pin"
    bob_pin = f"/api/members/{bob['id']}/pin"
    client.put(pin, json={"pin": "1234"})
    client.put(bob_pin, json={"pin": "1234"})

    now = 0
    client.app.state.member_pin_attempts.clock = lambda: now
    for index in range(5):
        now = 10 * index
        if index % 3 == 0:
            response = client.post(verify, json={"pin": "0000"})
        elif index % 3 == 1:
            response = client.put(pin, json={"pin": "5678", "current_pin": "0000"})
        else:
            response = client.request("DELETE", pin, json={"current_pin": "0000"})
        assert (response.status_code, response.json()["code"]) == (422, "pin_incorrect")

    locked = client.post(verify, json={"pin": "1234"})
    assert (locked.status_code, locked.json()["code"]) == (429, "pin_locked")
    assert locked.json()["params"] == {"retry_after": 260}
    assert client.put(pin, json={"pin": "5678", "current_pin": "1234"}).status_code == 429
    assert client.request("DELETE", pin, json={"current_pin": "1234"}).status_code == 429
    assert client.post(f"/api/members/{bob['id']}/verify-pin", json={"pin": "1234"}).status_code == 204

    now = 300
    assert client.post(verify, json={"pin": "1234"}).status_code == 204
    for _ in range(5):
        assert client.post(verify, json={"pin": "0000"}).status_code == 422
    assert client.post(verify, json={"pin": "1234"}).status_code == 429
    assert client.request("DELETE", pin, json={"force": True}).status_code == 200
    assert client.put(pin, json={"pin": "1234"}).status_code == 200
    assert client.post(verify, json={"pin": "1234"}).status_code == 204

"""Shortfall decisions and read-only restock purchase drafts."""

from datetime import date

import pytest

from stock_manager.api.models import Item
from tests.helpers import make_item_create_payload, make_restock_create_payload


def _restock(client, **overrides):
    fields = {"category_id": client.get("/api/categories").json()[0]["id"], **overrides}
    response = client.post("/api/restock", json=make_restock_create_payload(**fields))
    assert response.status_code == 201, response.text
    return response.json()


def _stock(client, **fields):
    payload = make_item_create_payload(
        category_id=client.get("/api/categories").json()[0]["id"],
        name="番茄", purchase_date="2026-01-01", unopened_expiration_date="2026-01-08",
    )
    response = client.post("/api/items", json={**payload, **fields})
    assert response.status_code == 201, response.text
    return response.json()


@pytest.mark.parametrize("action, status, remaining", [
    ("keep", "pending", 7),
    ("drop", "done", 0),
])
def test_shortfall_actions_and_response(client, db_session, action, status, remaining):
    item = _restock(client)
    path = f"/api/restock/{item['id']}"
    request = {"purchased_quantity": 5, "location": "Fridge"}
    missing = client.post(f"{path}/done", json=request)
    assert (missing.status_code, missing.json()["code"]) == (422, "restock_remaining_action_required")
    assert missing.json()["params"] == {"restock_quantity": 12, "purchased_quantity": 5}
    assert db_session.query(Item).count() == 0
    assert client.get(path).json() == item

    result = client.post(f"{path}/done", json={**request, "remaining_action": action})
    assert result.status_code == 200, result.text
    stock = db_session.query(Item).one()
    assert stock.quantity_value == 5
    assert result.json() == {
        "message": "Added 5.0 个 to stock", "status": status,
        "remaining_quantity": remaining, "stock_item_id": stock.id,
    }
    assert client.get(path).json()["status"] == status


@pytest.mark.parametrize("listed_quantity, purchased, action", [(12, 12, "keep"), (12, 15, "drop"), (None, 5, None)])
def test_purchase_without_shortfall_completes(client, listed_quantity, purchased, action):
    item = _restock(client, quantity_value=listed_quantity)
    result = client.post(f"/api/restock/{item['id']}/done", json={
        "purchased_quantity": purchased, "location": "Fridge", "remaining_action": action,
    })
    assert result.status_code == 200, result.text
    assert (result.json()["status"], result.json()["remaining_quantity"]) == ("done", 0)


def test_stock_draft_uses_source_member_and_shelf_life(client, db_session, monkeypatch):
    monkeypatch.setattr("stock_manager.api.restock_draft.today", lambda db: date(2026, 11, 29))
    member = client.post("/api/members", json={"name": "Alex", "color": "#ABCDEF"}).json()
    payload = make_item_create_payload(
        name="番茄", category_id=client.get("/api/categories").json()[0]["id"],
        purchase_date="2026-01-01", unopened_expiration_date="2026-01-08",
        owner_member_id=member["id"],
    )
    payload.pop("owner")
    stock = client.post("/api/items", json=payload).json()
    item = _restock(client, name="西红柿", category_id=None, source_item_id=stock["id"])
    response = client.get(f"/api/restock/{item['id']}/stock-draft")
    assert response.status_code == 200, response.text
    assert response.json() == {
        "purchased_quantity": 12, "category_id": stock["category_id"], "owner": "Alex",
        "owner_member_id": member["id"], "location": stock["location"], "purchase_date": "2026-11-29",
        "unopened_expiration_date": "2026-12-06", "opened_expiration_date": None,
        "basis": {
            "purchased_quantity": "restock_item", "category_id": "source_item",
            "owner": "source_item", "owner_member_id": "source_item", "location": "source_item",
            "purchase_date": "today", "unopened_expiration_date": "source_item",
            "opened_expiration_date": "none",
        },
    }
    assert db_session.query(Item).count() == 1


def test_stock_draft_uses_latest_synonym_and_preserves_infinite(client):
    _stock(client, owner="Older")
    latest = _stock(client, owner="Latest", location="Pantry", unopened_expiration_date="infinite")
    item = _restock(client, name="西红柿")
    path = f"/api/restock/{item['id']}"
    result = client.get(f"{path}/stock-draft").json()
    assert (result["owner"], result["location"]) == (latest["owner"], latest["location"])
    assert result["unopened_expiration_date"] == "infinite"
    assert result["basis"]["owner"] == result["basis"]["owner_member_id"] == "last_same_name"
    assert result["basis"]["unopened_expiration_date"] == "last_same_name"
    assert client.post(f"{path}/done", json={"purchased_quantity": 12, "location": "Fridge"}).status_code == 200
    done = client.get(f"{path}/stock-draft")
    assert (done.status_code, done.json()["code"]) == (409, "restock_already_done")


def test_stock_draft_without_source_or_matching_name(client):
    item = _restock(client, quantity_value=None, category_id=None)
    result = client.get(f"/api/restock/{item['id']}/stock-draft").json()
    assert result["purchase_date"] == date.today().isoformat()
    for key, value in result["basis"].items():
        if key != "purchase_date":
            assert value == "none"
            assert result[key] is None

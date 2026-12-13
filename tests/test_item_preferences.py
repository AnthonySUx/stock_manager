from datetime import date

import pytest

from stock_manager.api.models import ActivityLog
from tests.helpers import make_item_create_payload
from tests.test_idempotency import repeat
from tests.test_intake import _category
from tests.test_trash import _restore


PREFS = dict(daily_usage=0.125, low_stock_days=3, restock_quantity=1.25, plan_priority=True)
DEFAULTS = dict(daily_usage=None, low_stock_days=None, restock_quantity=None, plan_priority=False)


def preferences(row):
    return {key: row[key] for key in PREFS}


def test_preferences_replay_patch_restore_and_clear(client, db_session):
    payload = make_item_create_payload(category_id=_category(db_session), label="A", **PREFS)
    item = repeat(client, "/api/items", payload)
    assert preferences(item) == PREFS and item["label"] == "A"
    path = f"/api/items/{item['id']}"
    updated = dict(PREFS, daily_usage=0, low_stock_days=0, restock_quantity=0.001)
    assert preferences(repeat(client, path, updated, method="PATCH")) == updated
    log = db_session.query(ActivityLog).filter_by(action="item.update").one()
    assert log.changes == {"daily_usage": [0.125, 0], "low_stock_days": [3, 0], "restock_quantity": [1.25, 0.001]}
    assert preferences(client.patch(path, json={"notes": "A"}).json()) == updated
    assert client.delete(path).is_success
    assert _restore(client, "item", item["id"]).is_success
    assert preferences(client.get(path).json()) == updated
    assert preferences(client.patch(path, json=DEFAULTS).json()) == DEFAULTS
    assert preferences(client.get("/api/items").json()[0]) == DEFAULTS


@pytest.mark.parametrize("field,value", [
    ("daily_usage", -0.001), ("daily_usage", 0.0001), ("daily_usage", 10**9),
    ("restock_quantity", 0), ("restock_quantity", -1), ("restock_quantity", 1.0001),
    ("low_stock_days", -1), ("low_stock_days", 1.5), ("low_stock_days", True),
    ("low_stock_days", 2**31), ("plan_priority", None), ("plan_priority", 1),
])
def test_invalid_preferences(client, db_session, field, value):
    payload = make_item_create_payload(category_id=_category(db_session))
    item = client.post("/api/items", json=payload).json()
    assert client.post("/api/items", json={**payload, field: value}).status_code == 422
    assert client.patch(f"/api/items/{item['id']}", json={field: value}).status_code == 422
    assert preferences(client.get(f"/api/items/{item['id']}").json()) == DEFAULTS


@pytest.mark.parametrize("source,unit,expected", [
    (True, "瓶", PREFS),
    (True, "盒", dict(PREFS, daily_usage=None, restock_quantity=None)),
    (False, "瓶", DEFAULTS),
])
def test_restock_preferences(client, db_session, source, unit, expected):
    category = _category(db_session)
    data = dict(name="牛奶", category_id=category, quantity_unit=unit, quantity_value=5)
    if source:
        payload = make_item_create_payload(category_id=category, **PREFS)
        data["source_item_id"] = client.post("/api/items", json=payload).json()["id"]
    row = client.post("/api/restock", json=data).json()
    done = client.post(f"/api/restock/{row['id']}/done", json={"purchased_quantity": 2, "remaining_action": "keep", "location": "A"})
    assert done.is_success, done.text
    stock = client.get(f"/api/items/{done.json()['stock_item_id']}").json()
    assert preferences(stock) == expected


def test_current_stock_filters_before_pagination(client, db_session):
    category = _category(db_session)
    payload = make_item_create_payload(category_id=category)
    ids = [client.post("/api/items", json={**payload, **extra}).json()["id"]
           for extra in ({}, {"location": "A"}, {"owner": "B"}, {}, {})]
    path = f"/api/items/{ids[0]}"
    assert client.post(path + "/consume", json={"quantity": 2}).is_success

    def listed(**params):
        return [row["id"] for row in client.get("/api/items", params=params).json()]

    assert listed() == ids
    assert listed(in_stock=True) == ids[1:]
    filters = dict(category=category, owner="me", location="冰箱", limit=1, offset=1, in_stock=True)
    assert listed(**filters) == ids[-1:]
    assert listed(**filters, status="active") == ids[-1:]
    assert listed(**filters, status="expired") == []
    assert listed(status="consumed", in_stock=True) == []
    assert client.patch(path, json={"quantity_value": 5, "expected_quantity_value": 0}).is_success
    assert listed(in_stock=True) == ids


def test_detail_refreshes_status_before_list(client, db_session, monkeypatch):
    today = date(2026, 12, 20)
    monkeypatch.setattr("stock_manager.api.services.household_today", lambda db: today)
    payload = make_item_create_payload(category_id=_category(db_session), purchase_date=today.isoformat(),
                                       unopened_expiration_date=today.isoformat())
    item = client.post("/api/items", json=payload).json()
    assert item["status"] == "expiring soon"
    today = date(2026, 12, 21)
    assert client.get(f"/api/items/{item['id']}").json()["status"] == "expired"

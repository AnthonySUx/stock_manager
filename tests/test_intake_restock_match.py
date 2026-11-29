"""Intake restock matches and household-date duplicate-purchase hints."""

import json
from datetime import datetime, timedelta

import pytest

from stock_manager.api import ai_client, localization
from stock_manager.api.models import Item, RestockItem
from tests.helpers import make_item_create_payload, make_restock_create_payload


def _restock(client, name, **fields):
    response = client.post("/api/restock", json=make_restock_create_payload(name=name, **fields))
    assert response.status_code == 201, response.text
    return response.json()


def _add(name, **fields):
    return {"op": "add", "candidate": {
        "name": name, "quantity_value": 2, "quantity_unit": "个", "confidence": 0.9, **fields,
    }}


def _parse(client, fake_ai, operations, draft=(), *, images=False):
    fake_ai.reply = json.dumps({"operations": operations, "unparsed_fragments": []})
    request = {"draft": {"items": list(draft)}}
    if images:
        return client.post("/api/intake/parse", data={"payload": json.dumps(request)}, files={
            "images": ("product.jpg", b"\xff\xd8\xffexample", "image/jpeg"),
        })
    return client.post("/api/intake/parse", json={
        **request, "input": {"type": "text", "text": "买了东西"},
    })


@pytest.mark.parametrize("images", [False, True])
def test_unique_synonym_match_is_suggested_in_text_and_images(client, fake_ai, monkeypatch, images):
    if images:
        monkeypatch.setenv("AI_VISION_ENABLED", "true")
        ai_client.reload_config()
    tomato = _restock(client, "西红柿")
    milk = _restock(client, "牛奶")
    op = _add("番茄")
    if images:
        op["source"] = {"input_kind": "product_overview", "image_index": 0}
    response = _parse(client, fake_ai, [op], images=images)
    assert response.status_code == 200, response.text
    result = response.json()
    candidate = result["operations"][0]["candidate"]
    assert (candidate["matched_restock_id"], candidate["restock_action"]) == (tomato["id"], "partial")
    assert {"code": "restock_match_suggested", "params": {"restock_id": str(tomato["id"])}} in candidate["warnings"]
    assert result["unmatched_restock"] == [
        {field: milk[field] for field in ("id", "name", "quantity_value", "quantity_unit")},
    ]


def test_ambiguous_and_claimed_entries_are_not_linked_again(client, fake_ai):
    milk = _restock(client, "牛奶")
    _restock(client, "番茄")
    _restock(client, "西红柿")
    egg = _restock(client, "鸡蛋")
    draft = [{
        "temporary_id": "cand_00000001", "name": "牛奶", "matched_restock_id": milk["id"],
        "confidence": 0.9, "source": {"input_kind": "text"},
    }]
    response = _parse(client, fake_ai, [
        _add("牛奶"), _add("番茄"), _add("鸡蛋"),
        _add("另一种蛋", matched_restock_id=egg["id"]),
    ], draft)
    assert response.status_code == 200, response.text
    result = response.json()
    assert [op["candidate"]["matched_restock_id"] for op in result["operations"]] == [
        None, None, None, egg["id"],
    ]
    assert [row["name"] for row in result["unmatched_restock"]] == ["番茄", "西红柿"]


def test_unmatched_includes_all_pending_in_list_order_after_draft_updates(client, db_session, fake_ai):
    rows = [RestockItem(name=f"清单 {i}", quantity_value=2, quantity_unit="个") for i in range(103)]
    rows[-1].needed_now_at = datetime(2026, 11, 29)
    db_session.add_all(rows)
    db_session.commit()
    draft = [{
        "temporary_id": "cand_00000001", "name": "旧候选", "matched_restock_id": rows[0].id,
        "confidence": 0.9, "source": {"input_kind": "text"},
    }]
    response = _parse(client, fake_ai, [{
        "op": "update", "temporary_id": draft[0]["temporary_id"],
        "changes": {"matched_restock_id": rows[1].id},
    }], draft)
    assert response.status_code == 200, response.text
    expected = [row["id"] for row in client.get("/api/restock").json() if row["id"] != rows[1].id]
    assert len(expected) == 102
    assert [row["id"] for row in response.json()["unmatched_restock"]] == expected


def test_purchase_warning_uses_household_day_for_stock_creation(client, db_session):
    assert client.patch("/api/settings", json={"default_timezone": "Pacific/Kiritimati"}).status_code == 200
    current = localization.today(db_session)
    start, _ = localization.household_day_utc_bounds(db_session, current)
    category_id = client.get("/api/categories").json()[0]["id"]
    ids = []
    for name, created_at in (
        ("西红柿", start - timedelta(seconds=1)),
        ("番茄", start),
        ("白菜", start + timedelta(hours=1)),
    ):
        response = client.post("/api/items", json=make_item_create_payload(name=name, category_id=category_id))
        assert response.status_code == 201, response.text
        item = db_session.get(Item, response.json()["id"])
        item.created_at = created_at
        ids.append(item.id)
        db_session.commit()
    assert localization.household_date(db_session, start - timedelta(seconds=1)) == current - timedelta(days=1)
    assert localization.household_date(db_session, start) == current
    pending = _restock(client, "西红柿", category_id=category_id)
    path = f"/api/restock/{pending['id']}"
    assert client.get(path).json()["stocked_today_item_ids"] == [ids[1]]
    assert client.get("/api/restock").json()[0]["stocked_today_item_ids"] == [ids[1]]
    response = client.post(f"{path}/done", json={"purchased_quantity": 12, "location": "Fridge"})
    assert response.status_code == 200, response.text
    assert client.get(path).json()["stocked_today_item_ids"] == []

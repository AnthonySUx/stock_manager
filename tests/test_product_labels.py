"""Product labels, receipt history, and packaging evidence."""

import json

import pytest

from stock_manager.api import ai_client
from stock_manager.api.models import ReceiptItemAlias
from tests.helpers import make_item_create_payload, make_restock_create_payload


def _stock(client, **fields):
    category_id = client.get("/api/categories").json()[0]["id"]
    return client.post("/api/items", json=make_item_create_payload(category_id=category_id, **fields))


def _parse(client, fake_ai, candidate, *, source=None, images=0):
    operation = {"op": "add", "candidate": candidate}
    if source is not None:
        operation["source"] = source
    fake_ai.reply = json.dumps({"operations": [operation], "unparsed_fragments": []})
    draft = {"draft": {"items": []}}
    if images:
        response = client.post("/api/intake/parse", data={"payload": json.dumps(draft)}, files=[
            ("images", (f"{i}.jpg", b"\xff\xd8\xffphoto", "image/jpeg")) for i in range(images)
        ])
    else:
        response = client.post("/api/intake/parse", json={
            **draft, "input": {"type": "text", "text": "Bought milk"},
        })
    assert response.status_code == 200, response.text
    return response.json()


def test_labels_are_trimmed_editable_and_searchable(client):
    response = _stock(client, name="牛奶", label=" 四叶 1L ")
    assert response.status_code == 201, response.text
    stock = response.json()
    assert stock["label"] == "四叶 1L"
    assert client.get("/api/items/search", params={"keyword": "四叶"}).json() == [stock]

    restock = client.post("/api/restock", json=make_restock_create_payload(
        name="牛奶", source_item_id=stock["id"], category_id=stock["category_id"],
    ))
    assert restock.status_code == 201, restock.text
    assert restock.json()["label"] == "四叶 1L"
    restock_url = f"/api/restock/{restock.json()['id']}"
    assert client.patch(restock_url, json={"label": "限定 2L "}).json()["label"] == "限定 2L"
    assert client.get(restock_url).json()["label"] == "限定 2L"
    assert client.patch(restock_url, json={"label": " "}).json()["label"] is None

    stock_url = f"/api/items/{stock['id']}"
    assert client.patch(stock_url, json={"label": "   "}).json()["label"] is None
    assert client.patch(stock_url, json={"label": "x" * 101}).status_code == 422
    created = client.post("/api/restock", json=make_restock_create_payload(label=" Fresh "))
    assert created.status_code == 201, created.text
    assert created.json()["label"] == "Fresh"


def test_depleted_stock_copies_label_to_restock(client):
    response = _stock(client, label="四叶 1L")
    assert response.status_code == 201, response.text
    stock = response.json()
    used = client.post(f"/api/items/{stock['id']}/consume", json={
        "quantity": stock["quantity_value"], "add_to_restock": True,
    })
    assert used.status_code == 200, used.text
    assert used.json()["restock_item"]["label"] == "四叶 1L"


def _receipt(**changes):
    return {
        "source": {"input_kind": "receipt"}, "name": None, "generic_name": "牛奶",
        "raw_name": "四叶 1L", "store_name": "Market", "label": " 四叶 1L ",
        "specificity": "specific_receipt_label", "quantity_value": 2,
        "quantity_unit": "瓶", "confidence": 0.9, **changes,
    }


def test_generic_name_and_label_are_kept_and_label_does_not_match_restock(client, fake_ai):
    response = client.post("/api/restock", json=make_restock_create_payload(name="四叶 1L"))
    assert response.status_code == 201, response.text
    listed = response.json()
    result = _parse(client, fake_ai, _receipt())
    candidate = result["operations"][0]["candidate"]
    assert (candidate["name"], candidate["label"], candidate["raw_name"]) == ("牛奶", "四叶 1L", "四叶 1L")
    assert candidate["matched_restock_id"] is None
    assert [item["id"] for item in result["unmatched_restock"]] == [listed["id"]]
    unknown = _parse(client, fake_ai, _receipt(generic_name=None, label=None, specificity="unknown"))
    candidate = unknown["operations"][0]["candidate"]
    assert (candidate["name"], candidate["label"], candidate["specificity"]) == (None, "四叶 1L", "unknown")


def test_confirm_learns_and_reuses_label_in_suggestions_and_auto_apply(client, db_session, fake_ai):
    category_id = client.get("/api/categories").json()[0]["id"]
    for index in range(3):
        response = client.post("/api/intake/confirm", json={"items": [{
            **_receipt(name="低脂牛奶", label=" 四叶低脂 1L "),
            "temporary_id": f"cand_{index + 1:08x}", "category_id": category_id,
            "location": "Fridge", "unopened_expiration_date": "infinite",
        }]})
        assert response.status_code == 201, response.text
        stock_id = response.json()["created"][0]["item_id"]
        assert client.get(f"/api/items/{stock_id}").json()["label"] == "四叶低脂 1L"
        result = _parse(client, fake_ai, _receipt())
        candidate = result["operations"][0]["candidate"]
        if index < 2:
            assert candidate["suggestions"][0]["label"] == "四叶低脂 1L"

    assert db_session.query(ReceiptItemAlias).one().confirmed_label == "四叶低脂 1L"
    assert candidate["auto_apply_allowed"] is True
    assert (candidate["name"], candidate["label"], candidate["location"]) == (
        "低脂牛奶", "四叶低脂 1L", "Fridge",
    )


@pytest.mark.parametrize("index", [1, 0, 2, -1, True, "1", None])
def test_receipt_accepts_only_a_different_uploaded_product_photo(client, fake_ai, monkeypatch, index):
    monkeypatch.setenv("AI_VISION_ENABLED", "true")
    ai_client.reload_config()
    result = _parse(
        client, fake_ai, _receipt(name="牛奶", price=4.99),
        source={"input_kind": "receipt", "image_index": 0, "product_image_index": index}, images=2,
    )
    operation, = result["operations"]
    candidate = operation["candidate"]
    assert (candidate["name"], candidate["label"], candidate["quantity_value"], candidate["price"]) == (
        "牛奶", "四叶 1L", 2, 4.99,
    )
    warning = {"code": "field_value_dropped", "params": {"field": "product_image_index"}}
    if type(index) is int and index == 1:
        assert operation["source"]["product_image_index"] == candidate["source"]["product_image_index"] == 1
        assert warning not in candidate["warnings"]
    else:
        assert "product_image_index" not in operation["source"]
        assert "product_image_index" not in candidate["source"]
        assert warning in candidate["warnings"]
    assert "Use the packaging for name and label" in fake_ai.system_prompts[0]

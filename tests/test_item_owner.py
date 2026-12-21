"""Member, free-text, and shared ownership across stock entry points."""

import pytest

from stock_manager.api.category_services import get_category_by_slug
from stock_manager.api.models import Item
from tests.helpers import make_item_create_payload, make_restock_create_payload


def _member(client, name="Alice"):
    result = client.post("/api/members", json={"name": name, "color": "#123456"})
    assert result.status_code == 201, result.text
    return result.json()["id"]


def _create_stock(client, db, **owner):
    payload = make_item_create_payload(category_id=get_category_by_slug(db, "dairy").id)
    payload.pop("owner")
    return client.post("/api/items", json={**payload, **owner})


def _restock(client, db, source=None):
    result = client.post("/api/restock", json=make_restock_create_payload(
        category_id=get_category_by_slug(db, "dairy").id, source_item_id=source, quantity_unit="bottle",
    ))
    assert result.status_code == 201, result.text
    return result.json()["id"]


def test_create_switch_clear_and_list_owners(client, db_session):
    alice = _member(client)
    member_item = _create_stock(client, db_session, owner_member_id=alice)
    assert member_item.status_code == 201, member_item.text
    member_item = member_item.json()
    text_item = _create_stock(client, db_session, owner="Pat").json()
    shared_item = _create_stock(client, db_session).json()
    assert shared_item["owner"] == ""
    assert shared_item["owner_member"] is None
    assert db_session.get(Item, member_item["id"]).owner == ""
    assert member_item["owner_member"] == {
        "id": alice, "name": "Alice", "color": "#123456", "archived": False,
    }

    for params, expected in [
        ({"owner_member_id": alice}, member_item),
        ({"owner": "pat"}, text_item),
        ({"owner": "none"}, shared_item),
    ]:
        assert client.get("/api/items", params=params).json() == [expected]

    path = f"/api/items/{member_item['id']}"
    client.patch(f"/api/members/{alice}", json={"name": "Allie"})
    assert client.get(path).json()["owner"] == "Allie"
    updated = client.patch(path, json={"owner": "  Chris  "}).json()
    assert (updated["owner"], updated["owner_member_id"]) == ("Chris", None)
    updated = client.patch(path, json={"owner_member_id": alice}).json()
    assert updated["owner"] == "Allie"
    updated = client.patch(path, json={"owner_member_id": None}).json()
    assert (updated["owner"], updated["owner_member"]) == ("", None)
    updated = client.patch(f"/api/items/{text_item['id']}", json={"owner": " "}).json()
    assert updated["owner"] == ""
    assert _create_stock(client, db_session, owner=" ").json()["owner"] == ""


def test_conflicting_unknown_and_archived_owners(client, db_session):
    alice = _member(client)
    bob = _member(client, "Bob")
    stock_id = _create_stock(client, db_session, owner_member_id=alice).json()["id"]
    path = f"/api/items/{stock_id}"
    for owner, code in (
        ({"owner_member_id": alice, "owner": "Pat"}, "item_owner_conflict"),
        ({"owner_member_id": 9999}, "member_invalid"),
    ):
        for response in (_create_stock(client, db_session, **owner), client.patch(path, json=owner)):
            assert (response.status_code, response.json()["code"]) == (422, code)
    client.post(f"/api/members/{alice}/archive")
    same = client.patch(path, json={"owner_member_id": alice, "notes": "Still assigned"})
    assert same.status_code == 200
    assert same.json()["owner_member"]["archived"] is True
    new = _create_stock(client, db_session, owner_member_id=alice)
    assert new.json()["code"] == "member_invalid"
    client.patch(path, json={"owner_member_id": bob})
    assert client.patch(path, json={"owner_member_id": alice}).json()["code"] == "member_invalid"


def test_search_matches_member_name_and_applies_owner_filters(client, db_session):
    alice = _member(client, "Alice")
    member_item = _create_stock(client, db_session, owner_member_id=alice).json()
    text_item = _create_stock(client, db_session, owner="Alice").json()
    shared_item = _create_stock(client, db_session).json()

    response = client.get("/api/items/search", params={"keyword": "aLIc"})
    assert response.status_code == 200
    assert response.json() == [member_item, text_item]

    for owner_filter, expected in (
        ({"owner_member_id": alice}, member_item),
        ({"owner": "alice"}, text_item),
        ({"owner": "none"}, shared_item),
    ):
        response = client.get("/api/items/search", params={"keyword": "牛奶", **owner_filter})
        assert response.status_code == 200
        assert response.json() == [expected]


@pytest.mark.parametrize("fields, code, extra_params", [
    ({"owner": "Alice", "owner_member_id": 9999}, "item_owner_conflict", {}),
    ({"owner_member_id": 9999}, "member_invalid", {"field": "owner_member_id"}),
])
def test_intake_owner_errors_include_row_index(client, db_session, fields, code, extra_params):
    item = {
        "temporary_id": "cand_00000001", "name": "Milk",
        "category_id": get_category_by_slug(db_session, "dairy").id,
        "quantity_value": 1, "quantity_unit": "bottle",
        "unopened_expiration_date": "infinite", "location": "Fridge",
    }
    response = client.post("/api/intake/confirm", json={
        "items": [item, {**item, "temporary_id": "cand_00000002", **fields}],
    })
    assert (response.status_code, response.json()["code"]) == (422, code)
    assert response.json()["params"] == {
        "index": 1, "temporary_id": "cand_00000002", **extra_params,
    }
    assert db_session.query(Item).count() == 0


@pytest.mark.parametrize("flow", ["restock", "intake"])
@pytest.mark.parametrize("owner_type", ["member", "text", "none"])
def test_purchase_inherits_owner_or_creates_shared_stock(client, db_session, flow, owner_type):
    member_id = _member(client)
    owner_fields = {"member": {"owner_member_id": member_id}, "text": {"owner": "Pat"}, "none": {}}
    source_id = None
    if owner_type != "none":
        source_id = _create_stock(client, db_session, **owner_fields[owner_type]).json()["id"]
    restock_id = _restock(client, db_session, source_id)
    if flow == "restock":
        response = client.post(f"/api/restock/{restock_id}/done", json={
            "purchased_quantity": 12, "location": "Fridge",
        })
        assert response.status_code == 200, response.text
    else:
        response = client.post("/api/intake/confirm", json={"items": [{
            "temporary_id": "cand_00000001", "name": "Milk",
            "category_id": get_category_by_slug(db_session, "dairy").id,
            "quantity_value": 12, "quantity_unit": "bottle",
            "unopened_expiration_date": "infinite", "location": "Fridge",
            "matched_restock_id": restock_id, "restock_action": "done",
        }]})
        assert response.status_code == 201, response.text
    created = db_session.query(Item).order_by(Item.id.desc()).first()
    assert created.owner_member_id == (member_id if owner_type == "member" else None)
    assert created.owner == ("Pat" if owner_type == "text" else "")


def test_intake_member_defaults_and_item_override(client, db_session):
    alice = _member(client)
    bob = _member(client, "Bob")
    item = {
        "temporary_id": "cand_00000001", "name": "Milk",
        "category_id": get_category_by_slug(db_session, "dairy").id,
        "quantity_value": 1, "quantity_unit": "bottle",
        "unopened_expiration_date": "infinite",
    }
    result = client.post("/api/intake/confirm", json={
        "defaults": {"location": "Fridge", "owner_member_id": alice},
        "items": [
            item,
            {**item, "temporary_id": "cand_00000002", "owner_member_id": bob},
            {**item, "temporary_id": "cand_00000003", "owner": " "},
        ],
    })
    assert result.status_code == 201, result.text
    assert [stock.owner_member_id for stock in db_session.query(Item).order_by(Item.id)] == [
        alice, bob, None,
    ]

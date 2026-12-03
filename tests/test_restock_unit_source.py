"""Shopping-unit provenance follows the restock row throughout its lifecycle."""

import pytest

from stock_manager.api import activity
from stock_manager.api.category_services import get_category_by_slug
from stock_manager.api.models import RestockItem
from tests.helpers import make_restock_create_payload


@pytest.mark.parametrize(
    ("fields", "stored_value"),
    [
        ({}, None),
        ({"unit_source": None}, None),
        ({"unit_source": "stored"}, None),
        ({"unit_source": "localized"}, "localized"),
    ],
)
def test_unit_source_is_normalized_on_create_and_exposed_on_reads(client, db_session, fields, stored_value):
    response = client.post("/api/restock", json=make_restock_create_payload(quantity_unit="片", **fields))
    assert response.status_code == 201
    created = response.json()
    assert created["unit_source"] == (stored_value or "stored")
    row = db_session.get(RestockItem, created["id"])
    assert row.unit_source == stored_value
    assert activity.snapshot(row)["unit_source"] == stored_value
    assert client.get(f"/api/restock/{row.id}").json()["unit_source"] == (stored_value or "stored")
    assert client.get("/api/restock").json()[0]["unit_source"] == (stored_value or "stored")


def test_patch_clears_unit_source_only_when_unit_changes_without_a_source(client, db_session):
    created = client.post("/api/restock", json=make_restock_create_payload(
        quantity_unit="片", unit_source="localized",
    )).json()
    item_id = created["id"]
    url = f"/api/restock/{item_id}"

    for payload, expected in [
        ({"notes": "Need more"}, "localized"),
        ({"quantity_unit": "片"}, "localized"),
        ({"quantity_unit": "杯"}, "stored"),
        ({"quantity_unit": "片", "unit_source": "localized"}, "localized"),
        ({"unit_source": None}, "stored"),
        ({"unit_source": "localized"}, "localized"),
        ({"unit_source": "stored"}, "stored"),
        ({"unit_source": "localized"}, "localized"),
        ({"quantity_unit": None}, "stored"),
    ]:
        response = client.patch(url, json=payload)
        assert response.status_code == 200
        assert response.json()["unit_source"] == expected
        db_session.expire_all()
        assert db_session.get(RestockItem, item_id).unit_source == (None if expected == "stored" else expected)

    assert client.patch(url, json={"unit_source": "other"}).status_code == 422
    assert client.post("/api/restock", json=make_restock_create_payload(unit_source="other")).status_code == 422


def test_remainder_duplicate_lookup_and_restore_preserve_unit_source(client, db_session):
    category_id = get_category_by_slug(db_session, "vegetables").id
    created = client.post("/api/restock", json=make_restock_create_payload(
        name="にんにく", quantity_value=3, quantity_unit="片", category_id=category_id, unit_source="localized",
    )).json()
    item_id = created["id"]
    url = f"/api/restock/{item_id}"
    purchase = client.post(f"{url}/done", json={
        "purchased_quantity": 1, "location": "Kitchen", "remaining_action": "keep",
    })
    assert purchase.status_code == 200
    remaining = client.get(url).json()
    assert (remaining["id"], remaining["quantity_value"], remaining["unit_source"]) == (item_id, 2, "localized")

    duplicates = client.get("/api/restock/duplicates", params={"name": created["name"]}).json()["candidates"]
    assert [(row["id"], row["unit_source"]) for row in duplicates] == [(item_id, "localized")]

    assert client.delete(url).status_code == 200
    assert client.post(f"/api/trash/restock/{item_id}/restore").status_code == 200
    assert client.get(url).json()["unit_source"] == "localized"

"""Needed-now shopping list flags and recipe gaps."""

from tests.helpers import make_restock_create_payload


def _entry(client, name, **fields):
    category_id = client.get("/api/categories").json()[0]["id"]
    response = client.post("/api/restock", json=make_restock_create_payload(
        name=name, category_id=category_id, **fields,
    ))
    assert response.status_code == 201, response.text
    return response.json()


def _action(client, item, action):
    response = client.post(f"/api/restock/{item['id']}/{action}")
    assert response.status_code == 200, response.text
    return response.json()


def test_mark_clear_repeat_and_keep_through_purchases(client):
    entry = _entry(client, "Egg")
    assert (entry["needed_now"], entry["needed_now_at"]) == (False, None)
    marked = _action(client, entry, "needed-now")
    assert marked["needed_now"] is True
    assert marked["needed_now_at"] is not None
    assert _action(client, entry, "needed-now") == marked
    cleared = _action(client, entry, "not-needed-now")
    assert (cleared["needed_now"], cleared["needed_now_at"]) == (False, None)
    assert _action(client, entry, "not-needed-now") == cleared

    marked = _action(client, entry, "needed-now")
    path = f"/api/restock/{entry['id']}"
    data = {"purchased_quantity": 5, "location": "Fridge", "remaining_action": "keep"}
    assert client.post(f"{path}/done", json=data).status_code == 200
    pending = client.get(path).json()
    assert (pending["quantity_value"], pending["needed_now_at"]) == (7, marked["needed_now_at"])
    assert pending["needed_now"] is True
    assert client.post(f"{path}/done", json={**data, "purchased_quantity": 7}).status_code == 200
    done = client.get(path).json()
    assert (done["needed_now"], done["needed_now_at"]) == (False, marked["needed_now_at"])
    for verb in ("needed-now", "not-needed-now"):
        response = client.post(f"{path}/{verb}")
        assert (response.status_code, response.json()["code"]) == (409, "restock_already_done")


def test_create_patch_filter_and_order(client):
    normal = _entry(client, "Milk")
    first_urgent = _entry(client, "Egg", needed_now=True)
    second_urgent = _entry(client, "Bread", needed_now=True)
    done = _entry(client, "Fruit", needed_now=True)
    assert client.post(f"/api/restock/{done['id']}/done", json={
        "purchased_quantity": 12, "location": "Fridge",
    }).status_code == 200

    def ids(**params):
        return [item["id"] for item in client.get("/api/restock", params=params).json()]

    assert ids() == [first_urgent["id"], second_urgent["id"], normal["id"], done["id"]]
    assert ids(needed_now=True, limit=1, offset=1) == [second_urgent["id"]]
    assert ids(needed_now=False) == [normal["id"], done["id"]]
    path = f"/api/restock/{first_urgent['id']}"
    assert client.patch(path, json={"needed_now": True}).json() == first_urgent
    assert client.patch(path, json={"needed_now": False}).json()["needed_now_at"] is None
    assert ids() == [second_urgent["id"], normal["id"], first_urgent["id"], done["id"]]


def test_recipe_gaps_mark_created_and_existing_items(client):
    existing = _entry(client, "西红柿")
    recipe = client.post("/api/recipes", json={
        "title": "Soup", "category": "soup",
        "ingredients": [{"ingredient_name": "番茄"}, {"ingredient_name": "鸡蛋"}],
    }).json()
    path = f"/api/recipes/{recipe['id']}/missing-to-restock"
    empty = client.post(path, json={}).json()
    assert empty["skipped"] == [{"name": "番茄", "reason": "already_pending"}]
    egg, = empty["created"]
    assert egg["needed_now"] is False
    assert client.delete(f"/api/restock/{egg['id']}").status_code == 200

    result = client.post(path, json={"needed_now": True}).json()
    egg, = result["created"]
    assert egg["needed_now"] is True
    assert result["skipped"] == [{"name": "番茄", "reason": "already_pending", "marked_needed_now": True}]
    tomato = client.get(f"/api/restock/{existing['id']}").json()
    assert tomato["needed_now_at"] == egg["needed_now_at"]

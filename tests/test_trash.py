"""Recovery, scoping, and expiration of recently deleted records."""

import json
from datetime import timedelta

from sqlalchemy import delete, select, update

from stock_manager.api import (
    ai_job_runner, dining_services, localization, meal_services, recipe_services, services,
)
from stock_manager.api.category_services import get_category_by_slug
from stock_manager.api.models import (
    DiningNote, HouseholdMember, Item, Meal, MealEntry, Recipe, RecipeUsageHistory, RestockItem, utcnow,
)
from tests.helpers import make_item_create_payload
from tests.test_recipe_photos import image_bytes


def _create(client, resource, body, headers=None):
    response = client.post(f"/api/{resource}", json=body, headers=headers)
    assert response.status_code == 201, response.text
    return response.json()


def _item(client, db, **fields):
    defaults = {"category_id": get_category_by_slug(db, "vegetables").id, **fields}
    payload = make_item_create_payload(**defaults)
    if "owner_member_id" in fields:
        payload.pop("owner")
    return _create(client, "items", payload)


def _restore(client, kind, identifier, headers=None):
    return client.post(f"/api/trash/{kind}/{identifier}/restore", headers=headers)


def test_all_five_types_can_be_restored_by_another_member(db_session, tmp_path, monkeypatch, request):
    monkeypatch.setenv("MEDIA_DIR", str(tmp_path / "media"))
    client = request.getfixturevalue("client")
    actor = _create(client, "members", {"name": "Deleter", "color": "#AABBCC"})
    rescuer = _create(client, "members", {"name": "Restorer", "color": "#AABBCC"})
    actor_headers = {"X-Member-Id": str(actor["id"])}
    rescuer_headers = {"X-Member-Id": str(rescuer["id"])}
    day = localization.today(db_session).isoformat()
    records = (
        ("item", "items", _item(client, db_session, name="Stock to restore")),
        ("restock", "restock", _create(client, "restock", {"name": "Restock to restore"})),
        ("recipe", "recipes", _create(client, "recipes", {
            "title": "Recipe to restore", "category": "soup", "steps": [{"step_number": 1, "instruction": "Simmer"}],
        })),
        ("meal", "meals", _create(client, "meals", {
            "date": day, "slot": "dinner", "note": "Meal to restore", "entries": [{"text": "Bread"}],
        })),
        ("dining_note", "dining-notes", _create(client, "dining-notes", {"title": "Note to restore", "eaten_on": day})),
    )

    recipe_id = records[2][2]["id"]
    note_id = records[4][2]["id"]
    recipe_path = f"/api/recipes/{recipe_id}"
    note_path = f"/api/dining-notes/{note_id}"
    cooked = client.post(f"{recipe_path}/cook", json={}).json()["usage_history_id"]
    photos = {}
    for kind, parent, extra in (("recipe", recipe_path, {"usage_history_id": cooked}),
                                ("dining_note", note_path, {})):
        photo = client.post(f"{parent}/photos", data=extra, files={"file": ("meal.png", image_bytes())})
        assert photo.status_code == 201, photo.text
        if kind == "recipe":
            photos[kind] = photo.json()["image_url"]
        else:
            photos[kind] = f"{parent}/photos/{photo.json()['id']}/image"

    # MySQL stores these deletion timestamps with second precision.
    deleted_at = utcnow().replace(microsecond=0) - timedelta(seconds=len(records))
    for index, (_, resource, record) in enumerate(records):
        with monkeypatch.context() as clock:
            moment = deleted_at + timedelta(seconds=index)
            for module in (services, recipe_services, meal_services, dining_services):
                clock.setattr(module, "utcnow", lambda: moment)
            response = client.delete(f"/api/{resource}/{record['id']}", headers=actor_headers)
        assert response.status_code in (200, 204)
        assert client.get(f"/api/{resource}/{record['id']}").status_code == 404
    assert all(client.get(path).status_code == 404 for path in photos.values())
    calendar = client.get("/api/calendar", params={"from": day, "to": day}).json()
    assert calendar["days"][0]["events"] == []

    assert _restore(client, "wish", 1).json()["code"] == "trash_type_invalid"
    entries = client.get("/api/trash").json()
    assert [row["type"] for row in entries] == [entry[0] for entry in reversed(records)]
    assert all((row["deleted_by_member_id"], row["deleted_by_member_name"]) == (
        actor["id"], "Deleter",
    ) for row in entries)
    assert [row["title"] for row in entries] == [
        "Note to restore", "Meal to restore", "Recipe to restore", "Restock to restore", "Stock to restore",
    ]

    for kind, resource, original in records:
        identifier = original["id"]
        assert _restore(client, kind, identifier, rescuer_headers).status_code == 200
        restored = client.get(f"/api/{resource}/{identifier}").json()
        for field in ("steps", "entries"):
            if field in original:
                assert restored[field] == original[field]
        assert restored["id"] == identifier
        if kind in photos:
            assert client.get(photos[kind]).status_code == 200
        assert _restore(client, kind, identifier).json()["code"] == "trash_not_found"
    assert client.get("/api/trash").json() == []


def test_restore_preserves_package_limit(client, db_session):
    item = _item(client, db_session, purchase_date="2026-12-18", opened_date="2026-12-19",
                 unopened_expiration_date="2026-12-20", opened_expiration_date="2026-12-22")
    url = f"/api/items/{item['id']}"
    assert client.delete(url).is_success
    assert _restore(client, "item", item["id"]).is_success
    assert client.get(url).json()["current_expiration_date"] == "2026-12-20"


def test_clean_soft_deletes_stock_and_restock_and_restore_detaches_owner(client, db_session):
    member = _create(client, "members", {"name": "Will be removed", "color": "#AABBCC"})
    category = _create(client, "categories", {"name": "Temporary"})
    actor = {"X-Member-Id": str(member["id"])}
    today = localization.today(db_session)
    item = _item(client, db_session, category_id=category["id"], owner_member_id=member["id"],
                 purchase_date=(today - timedelta(days=2)).isoformat(),
                 unopened_expiration_date=(today - timedelta(days=1)).isoformat())
    restock = _create(client, "restock", {"name": "Purchased stock", "category_id": category["id"]})
    assert client.post(f"/api/restock/{restock['id']}/done", headers=actor, json={
        "purchased_quantity": 1, "location": "Shelf",
    }).is_success
    # The stock added by completing restock has a live category reference.
    purchased = next(row for row in client.get("/api/items").json() if row["id"] != item["id"])
    assert client.delete(f"/api/items/{purchased['id']}", headers=actor).is_success

    assert client.post("/api/items/clean", headers=actor, params={"statuses": "expired"}).is_success
    assert client.post("/api/restock/clean", headers=actor, params={"status": "done"}).is_success
    assert {row["type"] for row in client.get("/api/trash").json()} == {"item", "restock"}
    for model, identifier in ((Item, item["id"]), (RestockItem, restock["id"])):
        table = model.__table__
        assert db_session.scalar(select(table.c.deleted_at).where(table.c.id == identifier)) is not None

    assert client.delete(f"/api/categories/{category['id']}").is_success
    db_session.execute(delete(HouseholdMember).where(HouseholdMember.id == member["id"]))
    db_session.commit()
    assert all(row["deleted_by_member_id"] is None and row["deleted_by_member_name"] is None
               for row in client.get("/api/trash").json())
    fallback = get_category_by_slug(db_session, "uncategorized").id
    for kind, path, record in (("item", "items", item), ("restock", "restock", restock)):
        assert _restore(client, kind, record["id"]).is_success
        recovered = client.get(f"/api/{path}/{record['id']}").json()
        assert recovered["category_id"] == fallback
        if kind == "item":
            assert recovered["owner_member_id"] is None


def test_deleted_recipe_removes_live_plan_and_preserves_trashed_meal_entry(client, db_session):
    recipe = _create(client, "recipes", {"title": "Former soup", "category": "soup"})
    day = localization.today(db_session).isoformat()
    meal_body = {"date": day, "slot": "dinner", "entries": [{"recipe_id": recipe["id"]}]}
    planned = _create(client, "meals", meal_body)
    historical = _create(client, "meals", {**meal_body, "status": "done"})
    trashed = _create(client, "meals", meal_body)
    assert client.delete(f"/api/meals/{trashed['id']}").status_code == 204
    assert client.delete(f"/api/recipes/{recipe['id']}").status_code == 200
    assert client.get(f"/api/meals/{planned['id']}").json()["entries"] == []

    assert _restore(client, "meal", trashed["id"]).is_success
    assert _restore(client, "recipe", recipe["id"]).is_success
    for meal in (historical, trashed):
        entry, = client.get(f"/api/meals/{meal['id']}").json()["entries"]
        assert (entry["id"], entry["recipe_id"], entry["text"]) == (
            meal["entries"][0]["id"], None, "Former soup",
        )


def test_deleted_recipe_and_stock_are_hidden_from_search_cook_dates_and_ai(client, db_session, fake_ai):
    stock = _item(client, db_session, name="番茄", unopened_expiration_date="infinite")
    recipe = _create(client, "recipes", {
        "title": "番茄汤", "category": "soup", "ingredients": [{"ingredient_name": "番茄", "quantity": "1", "unit": "pcs"}],
    })
    recipe_id = recipe["id"]
    path = f"/api/recipes/{recipe_id}"
    fake_ai.reply = json.dumps({"ideas": [{"title": "番茄汤", "matched_ingredients": []}]}, ensure_ascii=False)
    explore = {"mode": "natural_language", "natural_language": "今天做什么"}
    recipes = client.get("/api/recipes/recommendations").json()["recommendations"]
    assert recipe_id in {row["recipe_id"] for row in recipes}
    assert client.post("/api/recipes/explore", json=explore).json()["ideas"][0]["recipe_id"] == recipe_id
    assert "番茄" in fake_ai.prompts[-1]
    assert client.post(f"{path}/cook", json={}).status_code == 200
    day = localization.today(db_session).isoformat()
    meal = _create(client, "meals", {"date": day, "slot": "dinner", "status": "done",
                                     "entries": [{"recipe_id": recipe_id}]})
    assert meal["entries"][0]["last_cooked_on"] == day

    assert client.delete(path).status_code == 200
    assert client.get("/api/recipes", params={"query": "番茄"}).json() == []
    assert client.get("/api/recipes/recommendations").json()["recommendations"] == []
    assert client.get(f"/api/meals/{meal['id']}").json()["entries"][0]["last_cooked_on"] is None
    from stock_manager.api.calendar_services import last_cooked_dates

    assert last_cooked_dates(db_session, [recipe_id]) == {}
    calendar = client.get("/api/calendar", params={"from": day, "to": day}).json()
    assert calendar["totals"]["cooked"] == 0 and calendar["top_recipes"] == []
    assert client.delete(f"/api/items/{stock['id']}").status_code == 200
    assert client.get("/api/items/search", params={"keyword": "番茄"}).json() == []
    idea = client.post("/api/recipes/explore", json=explore).json()["ideas"][0]
    assert idea["recipe_id"] is None
    assert "番茄" not in fake_ai.prompts[-1] and "番茄汤" not in fake_ai.prompts[-1]
    assert _restore(client, "recipe", recipe_id).is_success
    assert last_cooked_dates(db_session, [recipe_id])[recipe_id].isoformat() == day


def test_prune_expires_all_five_types_and_keeps_cutoff_row(client, db_session, monkeypatch):
    now = utcnow().replace(microsecond=0)
    day = localization.today(db_session).isoformat()
    old = _item(client, db_session, name="Too old")
    cutoff = _item(client, db_session, name="Exactly thirty days")
    recent = _item(client, db_session, name="Keep me")
    restock = _create(client, "restock", {"name": "Expired restock"})
    recipe = _create(client, "recipes", {"title": "Expired recipe", "category": "soup"})
    assert client.post(f"/api/recipes/{recipe['id']}/cook", json={}).is_success
    meal = _create(client, "meals", {"date": day, "slot": "dinner", "entries": [{"text": "Expired entry"}]})
    note = _create(client, "dining-notes", {"title": "Expired note"})
    for route, record in (("items", old), ("items", cutoff), ("items", recent), ("restock", restock),
                          ("recipes", recipe), ("meals", meal), ("dining-notes", note)):
        assert client.delete(f"/api/{route}/{record['id']}").is_success
    for model, record in ((Item, old), (RestockItem, restock), (Recipe, recipe), (Meal, meal), (DiningNote, note)):
        db_session.execute(update(model).where(model.id == record["id"]).values(deleted_at=now - timedelta(days=31)))
    db_session.execute(update(Item).where(Item.id == cutoff["id"]).values(deleted_at=now - timedelta(days=30)))
    db_session.commit()
    monkeypatch.setattr(ai_job_runner, "utcnow", lambda: now)
    activity = client.get("/api/activity").json()
    client.app.state.ai_jobs.prune()
    assert client.get("/api/activity").json() == activity
    assert {row["id"] for row in client.get("/api/trash").json()} == {recent["id"], cutoff["id"]}
    assert db_session.scalar(select(MealEntry.__table__.c.id)) is None
    assert db_session.scalar(select(RecipeUsageHistory.__table__.c.id)) is None
    assert _restore(client, "item", old["id"]).json()["code"] == "trash_not_found"

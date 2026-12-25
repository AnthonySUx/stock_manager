"""Household activity trails and exercised write-route coverage."""

import json
from datetime import datetime
from uuid import UUID

import pytest
from sqlalchemy import func, select

from stock_manager.api import activity, media
from stock_manager.api.category_services import get_category_by_slug
from stock_manager.api.email_delivery import EmailDelivery
from stock_manager.api.models import ActivityLog, HouseholdMember, Recipe, RecipeEquipment, RecipeIngredient, RecipeStep
from stock_manager.api.recipe_schemas import RecipeCreate
from stock_manager.api.recipe_services import recipe_draft_hash
from tests.conftest import TEST_API_TOKEN
from tests.helpers import make_item_create_payload, make_restock_create_payload
from tests.test_accounts import bearer, credentials
from tests.test_recipe_photos import image_bytes

_WRITE_METHODS = {"POST", "PUT", "PATCH", "DELETE"}
_RECIPE_CHILD_TYPES = {"recipe_ingredient", "recipe_step", "recipe_equipment"}
_NOT_LOGGED = {
    ("POST", "/api/auth/email-code"): "Issuing a code does not change the account.",
    ("POST", "/api/account/email"): "Issuing a code does not change the account.",
    ("POST", "/api/account/confirmations"): "Signing a confirmation does not change the account.",
    ("POST", "/api/internal/accounts/exists"): "Checking account existence only reads account IDs.",
    ("POST", "/api/auth/prelogin"): "Prelogin reads public credential parameters.",
    ("POST", "/api/intake/parse"): "AI intake returns an unsaved draft.",
    ("POST", "/api/recipes/explore"): "AI exploration returns suggestions only.",
    ("POST", "/api/recipes/explore/stream"): "Streaming exploration returns suggestions only.",
    ("POST", "/api/recipes/explore/expand"): "AI expansion returns an unsaved draft.",
    ("POST", "/api/recipes/cook-preview"): "Preview can refresh derived stock statuses only.",
    ("POST", "/api/speech/transcribe"): "AI speech returns text without storing anything.",
    ("PUT", "/api/stock-holds/{cook_id}"): "In-use hints are temporary and do not change stock.",
    ("DELETE", "/api/stock-holds/{cook_id}"): "In-use hints are temporary and do not change stock.",
    ("POST", "/api/members/{member_id}/verify-pin"): "PIN verification only affects ephemeral attempts.",
}


def _write_routes(routes, prefix=""):
    for route in routes:
        include = getattr(route, "include_context", None)
        if include is not None:
            yield from _write_routes(include.included_router.routes, prefix + include.prefix)
        else:
            for method in _WRITE_METHODS & (getattr(route, "methods", None) or set()):
                yield method, prefix + route.path


def _member(client, name):
    response = client.post("/api/members", json={"name": name, "color": "#123456"})
    assert response.status_code == 201, response.text
    return response.json()["id"]


def _rows(db, after_id=0):
    return list(db.scalars(select(ActivityLog).execution_options(space_bypass=True).where(ActivityLog.id > after_id).order_by(ActivityLog.id)))


def _last_id(db):
    return db.scalar(select(func.max(ActivityLog.id)).execution_options(space_bypass=True)) or 0


@pytest.fixture
def activity_client(tmp_path, monkeypatch, request):
    monkeypatch.setenv("MEDIA_DIR", str(tmp_path / "media"))
    return request.getfixturevalue("client")


def test_every_write_route_has_a_transactional_activity_row(activity_client, db_session, fake_ai, monkeypatch):
    client, db = activity_client, db_session
    actor_id = _member(client, "Actor")
    headers = {"X-Member-Id": str(actor_id)}
    category_id = get_category_by_slug(db, "vegetables").id
    checked = set()

    def hit(method, template, *, path=None, body=None, photo=False):
        last = _last_id(db)
        kwargs = {"files": {"file": ("photo.png", image_bytes())}} if photo else {"json": body}
        response = client.request(method, path or template, headers=headers, **kwargs)
        assert 200 <= response.status_code < 300, (method, path or template, response.text)
        rows = _rows(db, after_id=last)
        assert rows, (method, template)
        assert len({row.operation_id for row in rows}) == 1
        assert all(row.source == "app" and row.member_id == actor_id for row in rows)
        checked.add((method, template))
        return response.json() if response.content else None

    def case(method, template, *, body=None, photo=False, **path_ids):
        return hit(method, template, path=template.format(**path_ids), body=body, photo=photo)

    category = hit("POST", "/api/categories", body={"name": "Activity category"})
    assert _rows(db)[-1].action == "category.create"
    case("PATCH", "/api/categories/{category_id}", category_id=category["id"], body={"name": "Updated name"})
    case("DELETE", "/api/categories/{category_id}", category_id=category["id"])

    stock_payload = make_item_create_payload(category_id=category_id, name="Stock", quantity_value=3)
    item = hit("POST", "/api/items", body=stock_payload)
    assert item["created_by_member_id"] == actor_id == item["created_by"]["id"]
    case("PATCH", "/api/items/{item_id}", item_id=item["id"], body={"notes": "Updated"})
    assert _rows(db)[-1].changes == {"notes": [None, "Updated"]}
    used = case("POST", "/api/items/{item_id}/consume", item_id=item["id"], body={
        "quantity": 1, "add_to_restock": True,
    })
    assert used["restock_item"]["created_by"]["id"] == actor_id
    case("DELETE", "/api/items/{item_id}", item_id=item["id"])
    case("POST", "/api/trash/{kind}/{record_id}/restore", kind="item", record_id=item["id"])
    assert _rows(db)[-1].action == "item.restore"

    expired = hit("POST", "/api/items", body=make_item_create_payload(
        category_id=category_id, purchase_date="2025-01-01", unopened_expiration_date="2025-01-02",
    ))
    hit("POST", "/api/items/clean", path="/api/items/clean?statuses=expired")
    assert (_rows(db)[-1].action, _rows(db)[-1].entity_id) == ("item.delete", str(expired["id"]))

    restock = hit("POST", "/api/restock", body=make_restock_create_payload(category_id=category_id))
    assert restock["created_by_member_id"] == actor_id
    case("PATCH", "/api/restock/{item_id}", item_id=restock["id"], body={"notes": "Restock"})
    for verb in ("needed-now", "not-needed-now", "shopping-check", "shopping-uncheck"):
        case("POST", f"/api/restock/{{item_id}}/{verb}", item_id=restock["id"])
    done = case("POST", "/api/restock/{item_id}/done", item_id=restock["id"], body={
        "purchased_quantity": 12, "location": "Pantry",
    })
    assert client.get(f"/api/items/{done['stock_item_id']}").json()["created_by"]["id"] == actor_id
    assert any(row.action == "restock.done" for row in _rows(db))
    hit("POST", "/api/restock/clean")
    case("DELETE", "/api/restock/{item_id}", item_id=used["restock_item"]["id"])

    recipe = hit("POST", "/api/recipes", body={
        "title": "Soup", "category": "soup",
        "ingredients": [{"ingredient_name": "Missing food"}],
    })
    recipe_id = recipe["id"]
    assert recipe["created_by"]["id"] == actor_id
    listed = client.get("/api/recipes").json()
    assert next(item for item in listed if item["id"] == recipe_id)["created_by"]["id"] == actor_id
    case("PATCH", "/api/recipes/{recipe_id}", recipe_id=recipe_id, body={"title": "Updated Soup"})
    case("POST", "/api/recipes/{recipe_id}/favorite", recipe_id=recipe_id)
    case("DELETE", "/api/recipes/{recipe_id}/favorite", recipe_id=recipe_id)
    gaps = case("POST", "/api/recipes/{recipe_id}/missing-to-restock", recipe_id=recipe_id)
    assert gaps["created"][0]["created_by"]["id"] == actor_id

    cook_item = hit("POST", "/api/items", body=stock_payload)
    last = _last_id(db)
    cooked = case("POST", "/api/recipes/{recipe_id}/cook", recipe_id=recipe_id, body={
        "consume_items": [{"item_id": cook_item["id"], "quantity": 3}], "add_depleted_to_restock": True,
        "notes": "x" * 250,
    })
    assert cooked["cooked_by"]["id"] == actor_id
    rows = {row.action: row for row in _rows(db, after_id=last)}
    assert set(rows) == {"recipe.cook", "item.consume", "restock.create"}
    assert rows["recipe.cook"].changes["usage_history_id"] == cooked["usage_history_id"]
    assert rows["recipe.cook"].changes["notes"] == "x" * 200
    assert rows["item.consume"].changes["quantity"] == 3
    assert rows["restock.create"].changes["created_by_member_id"] == actor_id
    assert client.get(f"/api/recipes/{recipe_id}/cook-history").json()[0]["cooked_by"]["id"] == actor_id

    photo = case("POST", "/api/recipes/{recipe_id}/photos", recipe_id=recipe_id, photo=True)
    assert photo["created_by_member_id"] == actor_id
    assert set(_rows(db)[-1].changes) == {"id", "sha256"}
    case("PATCH", "/api/recipes/{recipe_id}/photos/{photo_id}", recipe_id=recipe_id, photo_id=photo["id"],
         body={"position": 2})
    case("PUT", "/api/recipes/{recipe_id}/cover", recipe_id=recipe_id, body={"photo_id": photo["id"]})
    case("DELETE", "/api/recipes/{recipe_id}/cover", recipe_id=recipe_id)
    case("DELETE", "/api/recipes/{recipe_id}/photos/{photo_id}", recipe_id=recipe_id, photo_id=photo["id"])

    builtin = Recipe(title="Built-in", source_type="howtocook", source_name="HowToCook")
    db.add(builtin)
    db.commit()
    fork = case("POST", "/api/recipes/{recipe_id}/fork", recipe_id=builtin.id)
    assert fork["created_by"]["id"] == actor_id and fork["id"] != builtin.id
    case("DELETE", "/api/recipes/{recipe_id}", recipe_id=fork["id"])

    photo = case("POST", "/api/restock/{item_id}/photos", item_id=gaps["created"][0]["id"], photo=True)
    assert photo["created_by_member_id"] == actor_id
    case("PATCH", "/api/note-photos/{photo_id}", photo_id=photo["id"], body={"position": 3})
    case("DELETE", "/api/note-photos/{photo_id}", photo_id=photo["id"])

    member = hit("POST", "/api/members", body={"name": "Target", "color": "#123456"})
    target = member["id"]
    case("PATCH", "/api/members/{member_id}", member_id=target, body={"name": "Renamed"})
    case("PUT", "/api/members/{member_id}/pin", member_id=target, body={"pin": "3147"})
    pin_hash = db.get(HouseholdMember, target).pin_hash
    case("DELETE", "/api/members/{member_id}/pin", member_id=target, body={"force": True})
    case("POST", "/api/members/{member_id}/archive", member_id=target)
    serialized = json.dumps([row.changes for row in _rows(db)])
    assert all(value not in serialized for value in ('"3147"', pin_hash, "pin_hash", TEST_API_TOKEN))

    meal = hit("POST", "/api/meals", body={
        "date": "2026-11-29", "slot": "lunch", "entries": [{"recipe_id": recipe_id}],
    })
    meal_id = meal["id"]
    assert meal["created_by_member_id"] == actor_id
    case("PATCH", "/api/meals/{meal_id}", meal_id=meal_id, body={"note": "New note"})
    more = case("POST", "/api/meals/{meal_id}/entries", meal_id=meal_id, body={"text": "Dessert"})
    first, second = [entry["id"] for entry in more["entries"]]
    case("PUT", "/api/meals/{meal_id}/entries/order", meal_id=meal_id, body={"entry_ids": [second, first]})
    case("PUT", "/api/meals/{meal_id}/entries/{entry_id}/vote", meal_id=meal_id, entry_id=first,
         body={"value": "want"})
    case("DELETE", "/api/meals/{meal_id}/entries/{entry_id}/vote", meal_id=meal_id, entry_id=first)
    case("DELETE", "/api/meals/{meal_id}/entries/{entry_id}", meal_id=meal_id, entry_id=second)

    wish = hit("POST", "/api/wishes", body={"text": "Another soup"})
    case("PUT", "/api/wishes/{wish_id}/vote", wish_id=wish["id"], body={"value": "want"})
    case("DELETE", "/api/wishes/{wish_id}/vote", wish_id=wish["id"])
    case("POST", "/api/wishes/{wish_id}/plan", wish_id=wish["id"], body={"meal_id": meal_id})
    wish = hit("POST", "/api/wishes", body={"text": "No soup"})
    case("POST", "/api/wishes/{wish_id}/dismiss", wish_id=wish["id"])
    case("POST", "/api/meals/{meal_id}/status", meal_id=meal_id, body={"status": "skipped"})
    case("DELETE", "/api/meals/{meal_id}", meal_id=meal_id)

    hit("PATCH", "/api/settings", body={"expiration_reminder_days": 9})
    intake = hit("POST", "/api/intake/confirm", body={"items": [{
        "temporary_id": "cand_00000001", "name": "Egg", "category_id": category_id,
        "quantity_value": 1, "quantity_unit": "pcs", "location": "Fridge",
        "unopened_expiration_date": "infinite",
    }]})
    assert client.get(f"/api/items/{intake['created'][0]['item_id']}").json()["created_by"]["id"] == actor_id
    marker = "activity-must-not-contain-this-intake-text"
    fake_ai.reply = json.dumps({"operations": [], "unparsed_fragments": [marker]})
    job = hit("POST", "/api/intake/parse-jobs", body={
        "input": {"type": "text", "text": marker}, "draft": {"items": []},
    })
    submitted = _rows(db)[-1]
    assert submitted.action == "ai_job.create"
    client.portal.call(client.app.state.ai_jobs.drain)
    assert client.get(f"/api/ai-jobs/{job['job_id']}").json()["result"]["unparsed_fragments"] == [marker]
    case("DELETE", "/api/ai-jobs/{job_id}", job_id=job["job_id"])
    removed = _rows(db)[-1]
    assert removed.action == "ai_job.delete"
    assert removed.operation_id != submitted.operation_id
    assert set(removed.changes) == set(submitted.changes) == {"id", "kind", "status"}
    assert marker not in json.dumps([row.changes for row in _rows(db)])
    source_url = "https://example.invalid/private-screen-link"
    fake_ai.reply = json.dumps({"title": "Soup", "steps": ["Simmer."]})
    recipe_job = hit("POST", "/api/recipes/parse-text-jobs", body={
        "pages": [{"text": marker}], "locale": "en", "source_url": source_url,
    })
    client.portal.call(client.app.state.ai_jobs.drain)
    recipe_log = _rows(db)[-1]
    assert recipe_log.action == "ai_job.create"
    assert recipe_log.changes == {"id": recipe_job["job_id"], "kind": "recipe_parse", "status": "queued"}
    serialized = json.dumps([row.changes for row in _rows(db)])
    assert marker not in serialized and source_url not in serialized
    hit("POST", "/api/recipes/import", body={
        "format": "stock_manager.recipes", "version": 1,
        "recipes": [{"title": "Imported soup", "category": "soup", "ingredients": [{"ingredient_name": "rice"}]}],
    })
    assert _rows(db)[-1].action == "recipe.create"
    dining = hit("POST", "/api/dining-notes", body={"title": "Restaurant soup", "taste_notes": "x" * 250})
    assert dining["member_id"] == actor_id
    assert _rows(db)[-1].changes["taste_notes"] == "x" * 200
    note_id = dining["id"]
    case("PATCH", "/api/dining-notes/{note_id}", note_id=note_id, body={"place": "Bistro"})
    photo = case("POST", "/api/dining-notes/{note_id}/photos", note_id=note_id, photo=True)
    assert set(_rows(db)[-1].changes) == {"id", "sha256"}
    case("DELETE", "/api/dining-notes/{note_id}/photos/{photo_id}", note_id=note_id, photo_id=photo["id"])
    assert _rows(db)[-1].changes == {"id": photo["id"], "sha256": photo["sha256"]}
    fake_ai.reply = json.dumps({"title": "Soup", "steps": ["Simmer."], "guess_notes": "The method is uncertain."})
    guess = case("POST", "/api/dining-notes/{note_id}/guess-recipe", note_id=note_id, body={"locale": "en"})
    logged = _rows(db)[-1]
    assert logged.action == "ai_job.create"
    assert logged.changes == {"id": guess["job_id"], "kind": "recipe_guess", "status": "queued"}
    client.portal.call(client.app.state.ai_jobs.drain)
    case("DELETE", "/api/dining-notes/{note_id}", note_id=note_id)

    def account_write(method, path, authorization, body=None):
        last = _last_id(db)
        response = client.request(method, path, headers=authorization, json=body)
        assert 200 <= response.status_code < 300, (method, path, response.text)
        row, = _rows(db, after_id=last)
        assert row.source == "app" and row.member_id is None
        assert row.changes == {}
        checked.add((method, path))
        return response.json() if response.content else None

    keys = credentials()
    first = account_write("POST", "/api/auth/register", headers, {
        **keys, "email": "audit@example.test", "display_name": "Audit", "device_name": "Test device",
    })
    second = account_write("POST", "/api/auth/login", headers, {
        "email": "audit@example.test", "auth_key": keys["auth_key"], "device_name": "Other device",
    })
    primary = bearer(first["token"])
    account_write("POST", "/api/auth/logout", bearer(second["token"]))
    account_write("PATCH", "/api/account", primary, {"ui_locale": "en"})
    account_write("POST", "/api/account/password", primary, {**keys, "current_auth_key": keys["auth_key"]})
    account_write("POST", "/api/account/sessions/revoke-others", primary, {"auth_key": keys["auth_key"]})
    def space_write(method, template, action, authorization, *, body=None, **ids):
        last = _last_id(db)
        response = client.request(method, template.format(**ids), headers=authorization, json=body)
        assert 200 <= response.status_code < 300, (method, template, response.text)
        row, = _rows(db, after_id=last)
        assert row.source == "app" and row.entity_type == "space" and row.action == f"space.{action}"
        if action != "leave":
            assert row.member_id is not None
        checked.add((method, template))
        return response.json() if response.content else None

    guest = account_write("POST", "/api/auth/register", headers, {
        **keys, "email": "guest-audit@example.test", "display_name": "Guest", "device_name": "Test device",
    })
    guest_auth = bearer(guest["token"])
    room = space_write("POST", "/api/spaces", "create", primary, body={"name": "Audit shared space"})
    room_id = room["id"]
    personal_id = next(space["id"] for space in client.get("/api/spaces", headers=primary).json()
                       if space["kind"] == "personal")
    personal = {**primary, "X-Space-Id": str(personal_id)}
    room_auth = {**primary, "X-Space-Id": str(room_id)}
    source_member = client.get("/api/members", headers=personal).json()[0]["id"]
    target_member = client.get("/api/members", headers=room_auth).json()[0]["id"]
    category_id = client.get("/api/categories/flat", headers=personal).json()[0]["id"]
    for plural, entity, action, seed, extra in (
        ("recipes", "recipe", "copy", {"title": "Copy this recipe", "category": "soup"}, {}),
        ("meals", "meal", "copy", {"date": "2026-11-30", "slot": "dinner"}, {}),
        ("items", "item", "move", make_item_create_payload(category_id=category_id), {"location": "Pantry"}),
    ):
        response = client.post(f"/api/{plural}", headers=personal, json=seed)
        assert response.status_code == 201
        entity_id = response.json()["id"]
        template = f"/api/{plural}/{{{entity}_id}}/{action}"
        last = _last_id(db)
        response = client.post(template.format(**{f"{entity}_id": entity_id}), headers=personal,
                               json={"target_space_id": room_id, **extra})
        assert response.status_code == 201
        rows = _rows(db, after_id=last)
        expected = {(room_id, target_member)}
        if action == "move":
            expected.add((personal_id, source_member))
        assert {(row.space_id, row.member_id) for row in rows} == expected
        assert len(rows) == len(expected) and len({row.operation_id for row in rows}) == 1
        assert all(row.action == f"{entity}.{action}" and row.source == "app" for row in rows)
        checked.add(("POST", template))

    space_write("PATCH", "/api/spaces/{space_id}", "rename", primary, space_id=room_id, body={"name": "Updated"})
    invitation = space_write("POST", "/api/spaces/{space_id}/invites", "invite_create", primary, space_id=room_id)
    assert invitation["code"] not in json.dumps(_rows(db)[-1].changes)
    space_write("POST", "/api/spaces/join", "join", guest_auth, body=invitation)
    space_write("POST", "/api/spaces/{space_id}/leave", "leave", guest_auth, space_id=room_id)
    invitation = space_write("POST", "/api/spaces/{space_id}/invites", "invite_create", primary, space_id=room_id)
    space_write("POST", "/api/spaces/join", "join", guest_auth, body=invitation)
    guest_member_id = _rows(db)[-1].member_id
    space_write("DELETE", "/api/spaces/{space_id}/members/{member_id}", "remove", primary,
                space_id=room_id, member_id=guest_member_id, body={"auth_key": keys["auth_key"]})
    assert any(row.entity_type == "space" and row.entity_id == str(room_id) for row in _rows(db))
    assert client.post(f"/api/spaces/{room_id}/leave", headers=primary).status_code == 204
    assert not any(row.entity_type == "space" and row.entity_id == str(room_id) for row in _rows(db))
    space_write("POST", "/api/spaces/claim-legacy", "claim_legacy", guest_auth,
                body={"api_token": TEST_API_TOKEN, "member_id": actor_id})

    messages = []
    monkeypatch.setattr(EmailDelivery, "send", lambda self, message: messages.append(message))
    monkeypatch.setattr(client.app.state, "email_delivery", EmailDelivery("log"))
    before = _last_id(db)
    assert client.post("/api/auth/email-code", json={"email": "audit@example.test", "purpose": "reset"}).status_code == 202
    assert _last_id(db) == before
    reset = account_write("POST", "/api/auth/reset-password", {}, {
        **keys, "email": "audit@example.test", "device_name": "Reset device", "email_code": messages[-1].code,
    })
    primary = bearer(reset["token"])
    before = _last_id(db)
    assert client.post("/api/account/email", headers=primary, json={
        "email": "updated-audit@example.test", "auth_key": keys["auth_key"],
    }).status_code == 202
    assert _last_id(db) == before
    account_write("POST", "/api/account/email/confirm", primary, {"email_code": messages[-1].code})
    account_write("DELETE", "/api/account", primary, {"auth_key": keys["auth_key"]})

    assert checked.isdisjoint(_NOT_LOGGED)
    assert checked | set(_NOT_LOGGED) == set(_write_routes(client.app.routes))
    assert not (_RECIPE_CHILD_TYPES & {row.entity_type for row in _rows(db)})


def test_recipe_activity_contains_child_lists_and_only_logs_real_changes(client, db_session):
    db = db_session
    actor_id = _member(client, "Cook")
    headers = {"X-Member-Id": str(actor_id)}
    title = "Rice soup"
    children = {
        "ingredients": [
            {"ingredient_name": "rice", "quantity": "1", "unit": "cup", "sort_order": 0},
            {"ingredient_name": "water", "quantity": "3", "unit": "cup", "sort_order": 1},
            {"ingredient_name": "salt", "is_seasoning": True, "sort_order": 2},
        ],
        "steps": [
            {"step_number": 1, "instruction": "Rinse rice."},
            {"step_number": 2, "instruction": "煮" * 220},
        ],
        "equipment": [["oven"]],
    }
    expected = {
        "ingredients": [
            {"normalized_name": normalized, "quantity": None, "unit": None,
             "is_optional": False, "is_seasoning": False, **ing}
            for ing, normalized in zip(children["ingredients"], ("大米", "water", "盐"), strict=True)
        ],
        "steps": [children["steps"][0], {"step_number": 2, "instruction": "煮" * 200}],
        "equipment": [{"group_index": 0, "equipment_code": "oven"}],
    }

    last = _last_id(db)
    response = client.post("/api/recipes", headers=headers, json={"title": title, "category": "soup", **children})
    assert response.status_code == 201, response.text
    recipe_id = response.json()["id"]
    path = f"/api/recipes/{recipe_id}"
    created, = _rows(db, last)
    assert (created.entity_type, created.entity_id, created.action) == ("recipe", str(recipe_id), "recipe.create")
    assert created.changes["title"] == title
    assert {key: created.changes[key] for key in expected} == expected

    response = client.patch(path, headers=headers, json={"title": title, **children})
    assert response.status_code == 200, response.text
    assert not _rows(db, created.id)

    ingredients = [{**children["ingredients"][0], "quantity": "2"}, *children["ingredients"][1:]]
    response = client.patch(path, headers=headers, json={"ingredients": ingredients})
    assert response.status_code == 200, response.text
    quantity_edit, = _rows(db, created.id)
    edited_ingredients = [{**expected["ingredients"][0], "quantity": "2"}, *expected["ingredients"][1:]]
    assert (quantity_edit.entity_type, quantity_edit.entity_id, quantity_edit.action) == (
        "recipe", str(recipe_id), "recipe.update",
    )
    assert quantity_edit.changes == {"ingredients": [expected["ingredients"], edited_ingredients]}
    assert quantity_edit.member_id == actor_id and quantity_edit.operation_id != created.operation_id

    steps = [{"step_number": 1, "instruction": "Wash the rice."}, children["steps"][1]]
    response = client.patch(path, headers=headers, json={"title": "Rice porridge", "steps": steps})
    assert response.status_code == 200, response.text
    title_edit, = _rows(db, quantity_edit.id)
    edited_steps = [steps[0], expected["steps"][1]]
    assert (title_edit.entity_type, title_edit.entity_id, title_edit.action) == (
        "recipe", str(recipe_id), "recipe.update",
    )
    assert title_edit.changes == {"title": [title, "Rice porridge"], "steps": [expected["steps"], edited_steps]}

    response = client.delete(path, headers=headers)
    assert response.status_code == 200, response.text
    deleted, = _rows(db, title_edit.id)
    assert (deleted.entity_type, deleted.entity_id, deleted.action) == ("recipe", str(recipe_id), "recipe.delete")
    assert {key: deleted.changes[key] for key in expected} == {
        "ingredients": edited_ingredients, "steps": edited_steps, "equipment": expected["equipment"],
    }

    response = client.get("/api/activity", params={"entity_type": "recipe", "entity_id": recipe_id})
    assert response.status_code == 200, response.text
    rows = response.json()["items"]
    assert [row["id"] for row in rows] == [deleted.id, title_edit.id, quantity_edit.id, created.id]
    assert not (_RECIPE_CHILD_TYPES & {row.entity_type for row in _rows(db)})


def test_recipe_activity_orders_ingredients_before_and_after_a_swap(client, db_session):
    ingredients = [
        {"ingredient_name": "rice", "sort_order": 20},
        {"ingredient_name": "water", "sort_order": 10},
        {"ingredient_name": "salt", "sort_order": 10},
    ]
    response = client.post("/api/recipes", json={"title": "Rice soup", "category": "soup", "ingredients": ingredients})
    assert response.status_code == 201, response.text
    recipe_id = response.json()["id"]

    last = _last_id(db_session)
    ingredients[0]["sort_order"], ingredients[1]["sort_order"] = 10, 20
    response = client.patch(f"/api/recipes/{recipe_id}", json={"ingredients": ingredients})
    assert response.status_code == 200, response.text
    updated, = _rows(db_session, last)
    assert updated.action == "recipe.update"
    assert set(updated.changes) == {"ingredients"}
    before, after = updated.changes["ingredients"]
    assert [(row["ingredient_name"], row["sort_order"]) for row in before] == [
        ("water", 10), ("salt", 10), ("rice", 20),
    ]
    assert [(row["ingredient_name"], row["sort_order"]) for row in after] == [
        ("rice", 10), ("salt", 10), ("water", 20),
    ]


def test_recipe_fork_and_ai_save_each_emit_a_single_recipe_create(client, db_session):
    db = db_session
    draft = RecipeCreate(
        title="Soup", category="soup", ingredients=[{"ingredient_name": "rice"}],
        steps=[{"step_number": 1, "instruction": "Cook."}], equipment=[["oven"]],
    )
    source = Recipe(title=draft.title, category=draft.category, source_type="howtocook")
    source.ingredients = [RecipeIngredient(ingredient_name="rice", normalized_name="大米")]
    source.steps = [RecipeStep(step_number=1, instruction="Cook.")]
    db.add(source)
    db.flush()
    db.add(RecipeEquipment(recipe_id=source.id, group_index=0, equipment_code="oven"))
    db.commit()

    last = _last_id(db)
    response = client.post(f"/api/recipes/{source.id}/fork")
    assert response.status_code == 200, response.text
    fork_id = response.json()["id"]
    assert fork_id != source.id
    fork, = _rows(db, last)
    assert (fork.entity_type, fork.entity_id, fork.action) == ("recipe", str(fork_id), "recipe.create")
    assert fork.changes["base_recipe_id"] == source.id

    response = client.post("/api/recipes", json={**draft.model_dump(), "ai_draft_hash": recipe_draft_hash(draft)})
    assert response.status_code == 201, response.text
    ai_save, = _rows(db, fork.id)
    assert (ai_save.entity_type, ai_save.entity_id, ai_save.action) == (
        "recipe", str(response.json()["id"]), "recipe.create",
    )
    assert ai_save.changes["source_type"] == "ai_saved"
    for key in ("ingredients", "steps", "equipment"):
        assert ai_save.changes[key] and ai_save.changes[key] == fork.changes[key]


def test_failed_and_rolled_back_mutations_leave_no_log(client, db_session, monkeypatch):
    actor_id = _member(client, "Actor")
    headers = {"X-Member-Id": str(actor_id)}
    category_id = get_category_by_slug(db_session, "vegetables").id
    item = client.post("/api/items", headers=headers, json=make_item_create_payload(
        category_id=category_id, quantity_value=1,
    )).json()
    path = f"/api/items/{item['id']}/consume"
    last = _last_id(db_session)
    assert client.post(path, headers=headers, json={"quantity": 2}).status_code == 422
    assert not _rows(db_session, last)
    assert client.post(path, headers=headers, json={"quantity": 1}).status_code == 200
    last = _last_id(db_session)
    assert client.post(path, headers=headers, json={"quantity": 1}).status_code == 409
    assert not _rows(db_session, last)

    def explode(*args, **kwargs):
        raise RuntimeError("test activity insert failed")

    with monkeypatch.context() as patch:
        patch.setattr(activity, "record", explode)
        with pytest.raises(RuntimeError, match="test activity insert failed"):
            client.post("/api/items", headers=headers, json=make_item_create_payload(
                category_id=category_id, name="Rolled back",
            ))
    # The test client fixture reuses its Session in place of the request-scoped production session.
    db_session.rollback()
    assert not _rows(db_session, last)
    assert client.get("/api/items/search", params={"keyword": "Rolled back"}).json() == []


def test_log_filters_household_dates_cursor_and_live_member_name(client, db_session):
    actor_id = _member(client, "Actor")
    member = db_session.get(HouseholdMember, actor_id)
    assert client.patch("/api/settings", json={"default_timezone": "Asia/Tokyo"}).status_code == 200
    operation = activity.new_operation_id()
    subset = []
    for entity_id, stamp in [(10, "2026-11-28T14:59:59"), (11, "2026-11-28T15:00:00"),
                             (12, "2026-11-28T15:00:00")]:
        activity.record(db_session, member=member, action="item.create", entity_type="item",
                        entity_id=entity_id, changes={"name": "Test"}, operation_id=operation)
        db_session.flush()
        row = _rows(db_session)[-1]
        row.occurred_at = datetime.fromisoformat(stamp)
        subset.append(row.id)
    db_session.commit()
    assert client.post(f"/api/members/{actor_id}/archive").status_code == 200

    filters = {
        "from": "2026-11-29", "to": "2026-11-29", "member_id": actor_id, "entity_type": "item",
        "action": "item.create", "operation_id": operation, "limit": 1,
    }
    head = client.get("/api/activity", params=filters)
    assert head.status_code == 200, head.text
    page = head.json()
    assert [(row["id"], row["entity_id"]) for row in page["items"]] == [(subset[-1], 12)]
    assert page["items"][0]["member"] == {"id": actor_id, "name": "Actor", "color": "#123456", "archived": True}
    assert UUID(page["items"][0]["operation_id"])
    tail = client.get("/api/activity", params={**filters, "cursor": page["next_cursor"]}).json()
    assert [row["entity_id"] for row in tail["items"]] == [11]
    assert tail["next_cursor"] is None
    assert client.get("/api/activity", params={**filters, "entity_id": 12}).json()["next_cursor"] is None
    invalid = client.get("/api/activity", params={"cursor": "invalid"})
    assert (invalid.status_code, invalid.json()["code"]) == (422, "activity_cursor_invalid")
    assert media.available() is False


def test_creator_defaults_to_null_and_exempt_reads_do_not_log(client, db_session):
    category_id = get_category_by_slug(db_session, "vegetables").id
    response = client.post("/api/items", json=make_item_create_payload(category_id=category_id))
    assert response.status_code == 201, response.text
    item = response.json()
    assert item["created_by_member_id"] is item["created_by"] is None
    last = _last_id(db_session)
    assert client.get("/api/items").status_code == 200
    assert not _rows(db_session, last)

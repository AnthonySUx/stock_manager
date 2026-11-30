"""Run an isolation case for every business endpoint."""

import json
from datetime import date, timedelta
from uuid import uuid4

import pytest
from sqlalchemy import select

from stock_manager.api import ai_client, asr_client, media
from stock_manager.api.models import AIJob, ActivityLog, Base, Recipe, RecipePhoto, utcnow
from stock_manager.api.space_scope import CHILDREN, use_space
from tests.helpers import make_item_create_payload
from tests.space_isolation_cases import CASES, LIST, RESOURCE, STATE, STATELESS
from tests.conftest import TEST_API_TOKEN
from tests.test_accounts import bearer, credentials, register
from tests.test_ai_jobs import _payload
from tests.test_explore import IDEA
from tests.test_recipe_archive import _archive, _manifest
from tests.test_intake import _confirmed
from tests.test_recipe_photos import image_bytes
from tests.test_speech import _wav


EXEMPT_PREFIXES = ("/api/auth/", "/api/account", "/api/spaces")
EXEMPT = {"/api/health", "/api/capabilities"}
A_MARKER = "Sentinel Alpha"
B_MARKER = "Sentinel Beta"


def _routes(routes, prefix=""):
    for route in routes:
        include = getattr(route, "include_context", None)
        if include is not None:
            yield from _routes(include.included_router.routes, prefix + include.prefix)
        else:
            for method in getattr(route, "methods", ()):
                yield method, prefix + route.path


def test_every_business_route_has_one_isolation_case(client):
    business = {
        (method, path) for method, path in _routes(client.app.routes)
        if path.startswith("/api/") and path not in EXEMPT and not path.startswith(EXEMPT_PREFIXES)
    }
    assert len(CASES) == sum(map(len, (RESOURCE, LIST, STATE, STATELESS)))
    assert business == set(CASES)
    assert all("does not read or write space data" in case.reason for case in STATELESS.values())


def _space(client, email, marker):
    token = register(client, email, display_name=marker, **credentials()).json()["token"]
    headers = bearer(token)
    space = client.get("/api/spaces", headers=headers).json()[0]["id"]
    return space, {**headers, "X-Space-Id": str(space)}


def _photo(color="blue"):
    return {"file": ("photo.png", image_bytes(color=color), "image/png")}


def _post(client, headers, path, body=None, files=None):
    response = client.post(path, headers=headers, json=body, files=files)
    assert response.is_success, (path, response.text)
    return response.json()


def _seed(client, db, space_id, headers, marker):
    category = _post(client, headers, "/api/categories", {"name": marker, "recipe_usage": "always"})
    today = date.today()
    expiration = (today - timedelta(days=1)).isoformat()
    item_body = make_item_create_payload(
        category_id=category["id"], name=marker, purchase_date=expiration, unopened_expiration_date=expiration,
    )
    item = _post(client, headers, "/api/items", item_body)
    restock = _post(client, headers, "/api/restock", {"name": marker, "category_id": category["id"]})
    recipe = _post(client, headers, "/api/recipes", {"title": marker, "category": "soup", "ingredients": [{"ingredient_name": marker}]})
    meal = _post(client, headers, "/api/meals", {
        "date": "2026-11-30", "slot": "dinner", "note": marker, "entries": [{"text": marker}],
    })
    wish = _post(client, headers, "/api/wishes", {"text": marker})
    dining = _post(client, headers, "/api/dining-notes", {"title": marker, "eaten_on": "2026-11-30"})
    photo = _post(client, headers, f"/api/recipes/{recipe['id']}/photos", files=_photo())
    product_photo = _post(client, headers, f"/api/restock/{restock['id']}/photos", files=_photo())
    dining_photo = _post(client, headers, f"/api/dining-notes/{dining['id']}/photos", files=_photo())
    member = client.get("/api/members", headers=headers).json()[0]["id"]
    job = str(uuid4())
    with use_space(db, space_id):
        db.add(AIJob(id=job, kind="intake_parse", status="succeeded", request={}, result={}, expires_at=utcnow() + timedelta(days=1)))
        db.commit()
    return {
        "category_id": category["id"], "item_id": item["id"], "restock_id": restock["id"], "recipe_id": recipe["id"],
        "meal_id": meal["id"], "entry_id": meal["entries"][0]["id"], "wish_id": wish["id"],
        "note_id": dining["id"], "photo_id": photo["id"], "product_photo_id": product_photo["id"],
        "dining_photo_id": dining_photo["id"], "member_id": member, "job_id": job,
    }


@pytest.fixture
def worlds(tmp_path, monkeypatch, db_session, request):
    monkeypatch.setenv("MEDIA_DIR", str(tmp_path / "isolation-media"))
    client = request.getfixturevalue("client")
    a, alpha = _space(client, "alpha@example.test", A_MARKER)
    b, beta = _space(client, "beta@example.test", B_MARKER)
    return client, db_session, a, alpha, _seed(client, db_session, a, alpha, A_MARKER), b, beta


def _substitute(data, ids):
    if isinstance(data, dict):
        return {key: _substitute(value, ids) for key, value in data.items()}
    if isinstance(data, list):
        return [_substitute(value, ids) for value in data]
    if isinstance(data, str) and data.startswith("$"):
        return ids[data[1:]]
    return data


def _snapshot(db, space_id):
    snapshot = {}
    for table in Base.metadata.sorted_tables:
        if "space_id" in table.c:
            query = select(table).where(table.c.space_id == space_id).order_by(*table.primary_key.columns)
            snapshot[table.name] = db.execute(query).all()
    for child, parent_column, parent in CHILDREN:
        child_table, parent_table = child.__table__, parent.__table__
        parent_ids = select(parent_table.c.id).where(parent_table.c.space_id == space_id)
        query = select(child_table).where(child_table.c[parent_column].in_(parent_ids))
        snapshot[child_table.name] = db.execute(query.order_by(*child_table.primary_key.columns)).all()
    votes = Base.metadata.tables["meal_entry_votes"]
    entries = Base.metadata.tables["meal_entries"]
    meals = Base.metadata.tables["meals"]
    entry_ids = select(entries.c.id).join(meals, meals.c.id == entries.c.meal_id).where(meals.c.space_id == space_id)
    snapshot[votes.name] = db.execute(
        select(votes).where(votes.c.entry_id.in_(entry_ids)).order_by(*votes.primary_key.columns),
    ).all()
    return snapshot


def test_resource_routes_reject_foreign_ids_without_writes(worlds, fake_ai):
    client, db, a, _, source, b, beta = worlds
    own_category = client.get("/api/categories/flat", headers=beta).json()[0]["id"]
    before = _snapshot(db, a)
    for (method, template), case in RESOURCE.items():
        ids = source.copy()
        if template.startswith("/api/restock/"):
            ids["item_id"] = ids["restock_id"]
        if template.startswith("/api/note-photos/"):
            ids["photo_id"] = ids["product_photo_id"]
        elif template.startswith("/api/dining-notes/"):
            ids["photo_id"] = ids["dining_photo_id"]
        body = _substitute(case.body, ids)
        if case.upload == "item":
            body = make_item_create_payload(category_id=source["category_id"])
        if case.upload == "intake":
            body = {"items": [_confirmed(db, category_id=own_category, matched_restock_id=source["restock_id"])],
                    "defaults": {"owner": "Test", "location": "Fridge"}}
        response = client.request(
            method, template.format(**ids), headers=beta, json=body,
            params=_substitute(case.query, ids), files=_photo() if case.upload == "photo" else None,
        )
        assert response.status_code == 404, (method, template, response.text)
        assert _snapshot(db, a) == before, (method, template)


def test_lists_and_searches_exclude_the_other_space(worlds):
    client, db, a, _, source, b, beta = worlds
    _seed(client, db, b, beta, B_MARKER)
    for (method, template), case in LIST.items():
        path = template.replace("{product_key:path}", "sentinel alpha")
        response = client.request(method, path, headers=beta, params=case.query)
        assert response.is_success, (template, response.text)
        assert A_MARKER not in response.text, template
        if template == "/api/ai-jobs":
            assert source["job_id"] not in response.text
        if template == "/api/note-photos/products/{product_key:path}":
            assert response.json() == []


def test_stateless_routes_still_require_space_membership(worlds, monkeypatch):
    client, _, a, _, _, _, beta = worlds
    monkeypatch.setenv("AI_ASR_PROVIDER", "deepseek")
    monkeypatch.setenv("AI_API_KEY", "dummy-test-key")
    ai_client.reload_config()

    async def fake_transcribe(*args):
        return "Recorded words", 50

    monkeypatch.setattr(asr_client, "transcribe", fake_transcribe)
    for method, path in STATELESS:
        upload = {"audio": ("clip.wav", _wav(), "audio/wav")} if method == "POST" else None
        denied = client.request(method, path, headers={**beta, "X-Space-Id": str(a)}, files=upload)
        assert (denied.status_code, denied.json()["code"]) == (404, "space_not_found")
        accepted = client.request(method, path, headers=beta, files=upload)
        assert accepted.status_code == 200, (path, accepted.text)
        if upload:
            assert accepted.json() == {"transcript": "Recorded words", "duration_ms": 50}
        elif path == "/api/equipment":
            assert accepted.json()["codes"]
        else:
            assert accepted.json()[0]["name"] == "HowToCook"


def test_space_state_routes_keep_the_other_space_unchanged(worlds, fake_ai):
    client, db, a, alpha, _, b, beta = worlds
    beta_rows = _seed(client, db, b, beta, B_MARKER)
    _post(client, beta, f"/api/restock/{beta_rows['restock_id']}/done", {"purchased_quantity": 1, "location": "Counter"})
    assert client.patch("/api/settings", headers=alpha, json={"expiration_reminder_days": 9}).status_code == 200
    before = _snapshot(db, a)
    checked = set()

    def run(method, path, *, expect=200, **kwargs):
        response = client.request(method, path, headers=beta, **kwargs)
        assert response.status_code == expect, (method, path, response.text)
        checked.add((method, path))
        assert _snapshot(db, a) == before, (method, path)
        return response

    assert run("GET", "/api/settings").json()["expiration_reminder_days"] == "2"
    assert run("PATCH", "/api/settings", json={"expiration_reminder_days": 4}).json()["expiration_reminder_days"] == "4"
    assert client.get("/api/settings", headers=alpha).json()["expiration_reminder_days"] == "9"
    span = {"from": "2026-11-30", "to": "2026-11-30"}
    calendar = run("GET", "/api/calendar", params=span).text
    assert B_MARKER in calendar and A_MARKER not in calendar

    assert run("POST", "/api/members", expect=409, json={
        "name": "New member", "color": "#123456",
    }).json()["code"] == "member_managed_by_space"
    assert run("POST", "/api/recipes", expect=201, json={"title": "Only Beta", "category": "soup"}).json()["title"] == "Only Beta"
    archive = _archive(_manifest({"title": "Only Beta import", "category": "soup"}))
    assert run("POST", "/api/recipes/import", files={
        "file": ("recipes.zip", archive, "application/zip"),
    }).json()["created"]
    assert "Only Beta import" in client.get("/api/recipes", headers=beta).text

    fake_ai.reply = json.dumps({"operations": [], "unparsed_fragments": ["scoped intake"]})
    assert run("POST", "/api/intake/parse", json=_payload(B_MARKER)).json()["unparsed_fragments"] == ["scoped intake"]
    assert A_MARKER not in fake_ai.prompts[-1]
    job = run("POST", "/api/intake/parse-jobs", expect=202, json=_payload(B_MARKER)).json()["job_id"]
    client.portal.call(client.app.state.ai_jobs.drain)
    assert client.get(f"/api/ai-jobs/{job}", headers=alpha).status_code == 404
    assert client.get(f"/api/ai-jobs/{job}", headers=beta).json()["status"] == "succeeded"
    assert A_MARKER not in fake_ai.prompts[-1]

    fake_ai.reply = json.dumps({"title": "Beta soup", "ingredients": [], "steps": ["Cook"]})
    job = run("POST", "/api/recipes/parse-text-jobs", expect=202, json={
        "pages": [{"text": B_MARKER}], "locale": "en",
    }).json()["job_id"]
    client.portal.call(client.app.state.ai_jobs.drain)
    assert client.get(f"/api/ai-jobs/{job}", headers=alpha).status_code == 404
    assert client.get(f"/api/ai-jobs/{job}", headers=beta).json()["status"] == "succeeded"
    assert A_MARKER not in fake_ai.prompts[-1]

    fake_ai.reply = json.dumps({"title": "Beta draft", "ingredients": [], "steps": ["Cook"]})
    run("POST", "/api/recipes/explore/expand", json={"idea": IDEA, "locale": "en"})
    assert A_MARKER not in fake_ai.prompts[-1]
    run("POST", "/api/items/clean", params={"statuses": "expired"})
    assert beta_rows["item_id"] not in {item["id"] for item in client.get("/api/items", headers=beta).json()}
    run("POST", "/api/restock/clean", params={"status": "done"})
    assert client.get(f"/api/restock/{beta_rows['restock_id']}", headers=beta).status_code == 404
    assert checked == set(STATE)


def test_two_spaces_share_photo_bytes_and_isolate_photo_ids_and_covers(worlds):
    client, db, a, alpha, _, b, beta = worlds
    builtin = Recipe(source_type="howtocook", title="Global recipe")
    db.add(builtin)
    db.flush()
    recipe_id = builtin.id
    for color in ("green", "yellow"):
        from dataclasses import asdict

        db.add(RecipePhoto(recipe_id=recipe_id, origin="howtocook", position=0, **asdict(media.store_image(image_bytes(color=color)))))
    db.commit()
    photos = client.get(f"/api/recipes/{recipe_id}/photos", headers=alpha).json()["photos"]
    first, second = (photo["id"] for photo in photos)
    for headers, photo_id in ((alpha, first), (beta, second)):
        result = client.put(f"/api/recipes/{recipe_id}/cover", headers=headers, json={"photo_id": photo_id})
        assert result.status_code == 200 and result.json()["cover"]["id"] == photo_id
    for headers, photo_id in ((alpha, first), (beta, second)):
        result = client.get(f"/api/recipes/{recipe_id}/photos", headers=headers).json()
        assert result["cover"]["id"] == photo_id
        assert [photo["id"] for photo in result["photos"] if photo["is_cover"]] == [photo_id]

    assert client.patch(f"/api/recipes/{recipe_id}/photos/{first}", headers=alpha, json={"hidden": True}).json()["hidden"]
    assert not next(photo["hidden"] for photo in client.get(
        f"/api/recipes/{recipe_id}/photos", headers=beta,
    ).json()["photos"] if photo["id"] == first)

    before = set(media.require_media().rglob("*.jpg"))
    uploaded_a = _post(client, alpha, f"/api/recipes/{recipe_id}/photos", files=_photo("red"))
    uploaded_b = _post(client, beta, f"/api/recipes/{recipe_id}/photos", files=_photo("red"))
    assert len(set(media.require_media().rglob("*.jpg")) - before) == 2  # One full-size file and its thumbnail.
    assert uploaded_a["id"] != uploaded_b["id"]
    for local, foreign, headers in ((uploaded_a, uploaded_b, alpha), (uploaded_b, uploaded_a, beta)):
        assert client.get(local["image_url"], headers=headers).status_code == 200
        assert client.get(foreign["image_url"], headers=headers).status_code == 404
        assert foreign["id"] not in {p["id"] for p in client.get(
            f"/api/recipes/{recipe_id}/photos", headers=headers,
        ).json()["photos"]}

    fork = _post(client, alpha, f"/api/recipes/{recipe_id}/fork")
    copied = client.get(f"/api/recipes/{fork['id']}/photos", headers=alpha).json()["photos"]
    assert copied and all(client.get(photo["image_url"], headers=beta).status_code == 404 for photo in copied)


def test_claim_legacy_and_session_member_rules(worlds):
    client, _, _, alpha, _, _, beta = worlds
    legacy_member = _post(client, {}, "/api/members", {"name": "Legacy", "color": "#123456"})
    other_member = _post(client, {}, "/api/members", {"name": "Other legacy", "color": "#123456"})
    path = "/api/spaces/claim-legacy"
    body = {"api_token": TEST_API_TOKEN, "member_id": legacy_member["id"]}
    assert client.post(path, headers=alpha, json={**body, "api_token": "test-wrong-token"}).json()["code"] == "legacy_claim_invalid"
    claimed = _post(client, alpha, path, body)
    assert claimed["can_remove"]
    assert client.post(path, headers=beta, json=body).json()["code"] == "legacy_claim_invalid"
    assert not _post(client, beta, path, {**body, "member_id": other_member["id"]})["can_remove"]

    headers = {**alpha, "X-Space-Id": str(claimed["id"]), "X-Member-Id": str(other_member["id"])}
    self_url = f"/api/members/{legacy_member['id']}"
    other_url = f"/api/members/{other_member['id']}"
    assert client.patch(self_url, headers=headers, json={"name": "Self"}).status_code == 200
    refused = client.patch(other_url, headers=headers, json={"name": "Other"})
    assert (refused.status_code, refused.json()["code"]) == (403, "member_not_self")
    assert client.patch(other_url, headers=headers, json={"position": 8}).status_code == 200
    assert client.post(other_url + "/archive", headers=headers).json()["code"] == "member_managed_by_space"


def test_account_and_deleted_space_logs_are_isolated(worlds):
    client, db, _, alpha, _, b, beta = worlds
    account_id = client.get("/api/account", headers=alpha).json()["id"]
    beta_id = client.get("/api/account", headers=beta).json()["id"]
    shared = _post(client, alpha, "/api/spaces", {"name": "Temporary shared"})["id"]
    with_shared = {**alpha, "X-Space-Id": str(shared)}
    assert client.get("/api/activity", headers=with_shared).json()["items"][0]["action"] == "space.create"
    assert client.get("/api/activity", headers=beta).json()["items"] == []
    assert all(not r["action"].startswith("account.") for r in client.get("/api/activity", headers=alpha).json()["items"])

    def account_actions(identifier):
        return list(db.scalars(select(ActivityLog).where(
            ActivityLog.entity_type == "account", ActivityLog.entity_id == str(identifier), ActivityLog.space_id.is_(None),
        ).execution_options(space_bypass=True)))

    beta_before = [r.id for r in account_actions(beta_id)]
    assert account_actions(account_id)
    assert client.post(f"/api/spaces/{shared}/leave", headers=alpha).status_code == 204
    assert not db.scalars(select(ActivityLog).where(
        ActivityLog.space_id == shared,
    ).execution_options(space_bypass=True)).all()
    assert [r.id for r in account_actions(beta_id)] == beta_before
    assert client.request("DELETE", "/api/account", headers=alpha, json={"auth_key": credentials()["auth_key"]}).status_code == 204
    remaining, = account_actions(account_id)
    assert (remaining.action, remaining.changes, remaining.member_id) == ("account.delete", {}, None)
    assert [r.id for r in account_actions(beta_id)] == beta_before
    assert client.get("/api/activity", headers=beta).json()["items"] == []


def test_local_mutations_reject_foreign_body_references(worlds, fake_ai):
    client, db, a, _, foreign, b, beta = worlds
    local = _seed(client, db, b, beta, B_MARKER)
    before = _snapshot(db, a)
    for method, path, body in (
        ("POST", "/api/restock", {"name": "Foreign source", "source_item_id": foreign["item_id"]}),
        ("POST", f"/api/recipes/{local['recipe_id']}/cook", {"consume_items": [{"item_id": foreign["item_id"], "quantity": 1}]}),
        ("POST", f"/api/recipes/{local['recipe_id']}/cook", {"meal_id": foreign["meal_id"]}),
        ("PUT", f"/api/meals/{local['meal_id']}/entries/order", {"entry_ids": [foreign["entry_id"]]}),
        ("PUT", f"/api/recipes/{local['recipe_id']}/cover", {"photo_id": foreign["photo_id"]}),
        ("POST", "/api/recipes/explore/expand", {"idea": {**IDEA, "recipe_id": foreign["recipe_id"]}}),
    ):
        response = client.request(method, path, json=body, headers=beta)
        assert response.status_code == 404, (path, response.text)
        assert _snapshot(db, a) == before


def test_deleting_last_member_only_removes_unreferenced_space_photos(worlds):
    client, db, _, alpha, _, _, beta = worlds
    room = _post(client, alpha, "/api/spaces", {"name": "Delete with photos"})
    scoped = {**alpha, "X-Space-Id": str(room["id"])}
    shared_recipe = _post(client, scoped, "/api/recipes", {"title": "Shared photo", "category": "soup"})
    own_recipe = _post(client, beta, "/api/recipes", {"title": "Other photo", "category": "soup"})
    shared_url = f"/api/recipes/{shared_recipe['id']}/photos"
    unused = _post(client, scoped, shared_url, files=_photo("green"))
    also_used = _post(client, scoped, shared_url, files=_photo("red"))
    kept = _post(client, beta, f"/api/recipes/{own_recipe['id']}/photos", files=_photo("red"))
    table = Base.metadata.tables["recipe_photos"]
    unused_digest = db.scalar(select(table.c.sha256).where(table.c.id == unused["id"]))
    retained_digest = db.scalar(select(table.c.sha256).where(table.c.id == also_used["id"]))
    assert media.image_path(unused_digest).is_file() and media.image_path(retained_digest).is_file()
    db.rollback()

    assert client.post(f"/api/spaces/{room['id']}/leave", headers=alpha).status_code == 204
    assert client.get(kept["image_url"], headers=beta).status_code == 200
    assert not media.image_path(unused_digest).exists()
    assert not media.image_path(unused_digest, "thumb").exists()
    assert media.image_path(retained_digest).is_file()


def test_ai_quota_follows_the_account_across_sessions_and_spaces(worlds, fake_ai, monkeypatch):
    from stock_manager.api.rate_limit import AIRateLimiter
    from tests.test_accounts import login

    client, _, _, alpha, _, _, beta = worlds
    monkeypatch.setattr(client.app.state, "ai_rate_limiter", AIRateLimiter(1, 600))
    fake_ai.reply = json.dumps({"operations": [], "unparsed_fragments": ["test"]})
    room = _post(client, alpha, "/api/spaces", {"name": "Same account other space"})
    new_token = login(client, "alpha@example.test").json()["token"]
    other_session = {**bearer(new_token), "X-Space-Id": str(room["id"])}
    path = "/api/intake/parse"
    assert client.post(path, headers=alpha, json=_payload()).status_code == 200
    locked = client.post(path, headers=other_session, json=_payload())
    assert (locked.status_code, locked.json()["code"]) == (429, "rate_limited")
    assert client.post(path, headers=beta, json=_payload()).status_code == 200
    assert client.get("/api/items", headers={"X-Space-Id": alpha["X-Space-Id"]}).json() == []


@pytest.mark.parametrize("delete_account", [False, True])
def test_legacy_data_survives_last_claimant_and_next_claimant_gets_removal_right(worlds, delete_account):
    client, db, _, first, _, _, next_claimant = worlds
    claim_path = "/api/spaces/claim-legacy"
    first_member = _post(client, {}, "/api/members", {"name": "First legacy profile", "color": "#123456"})
    next_member = _post(client, {}, "/api/members", {"name": "Unclaimed legacy profile", "color": "#654321"})
    first_claim = _post(client, first, claim_path, {"api_token": TEST_API_TOKEN, "member_id": first_member["id"]})
    assert first_claim["can_remove"] and first_claim["member_count"] == 1
    legacy_space_id = first_claim["id"]

    legacy_headers = {"X-Member-Id": str(next_member["id"])}
    categories = client.get("/api/categories/flat", headers=legacy_headers).json()
    preserved_item = _post(client, legacy_headers, "/api/items", make_item_create_payload(
        category_id=categories[0]["id"], name="Legacy stock to keep",
    ))
    recipe = _post(client, legacy_headers, "/api/recipes", {"title": "Legacy recipe to keep", "category": "soup"})
    photo = _post(client, legacy_headers, f"/api/recipes/{recipe['id']}/photos", files=_photo("orange"))
    original_image = client.get(photo["image_url"], headers=legacy_headers)
    assert original_image.status_code == 200

    if delete_account:
        result = client.request("DELETE", "/api/account", headers=first, json={"auth_key": credentials()["auth_key"]})
        assert client.get("/api/account", headers=first).status_code == 401
    else:
        result = client.post(f"/api/spaces/{legacy_space_id}/leave", headers=first)
        assert client.get("/api/items", headers={**first, "X-Space-Id": str(legacy_space_id)}).status_code == 404
    assert result.status_code == 204

    spaces = Base.metadata.tables["spaces"]
    stored = db.execute(select(spaces.c.legacy, spaces.c.remover_account_id).where(spaces.c.id == legacy_space_id)).one()
    assert stored == (True, None)
    assert [member["id"] for member in client.get("/api/members", headers=legacy_headers).json()] == [next_member["id"]]
    stock = client.get(f"/api/items/{preserved_item['id']}", headers=legacy_headers)
    assert (stock.status_code, stock.json()["name"]) == (200, preserved_item["name"])
    image = client.get(photo["image_url"], headers=legacy_headers)
    assert (image.status_code, image.content) == (200, original_image.content)

    new_claim = _post(client, next_claimant, claim_path, {"api_token": TEST_API_TOKEN, "member_id": next_member["id"]})
    assert new_claim["id"] == legacy_space_id
    assert new_claim["can_remove"] and new_claim["member_count"] == 1
    scoped = {**next_claimant, "X-Space-Id": str(legacy_space_id)}
    assert client.get(f"/api/items/{preserved_item['id']}", headers=scoped).status_code == 200


def test_member_can_edit_a_name_generated_on_join(worlds):
    client, _, _, owner, _, _, newcomer = worlds
    for auth in (owner, newcomer):
        assert client.patch("/api/account", headers=auth, json={"display_name": "妈妈"}).status_code == 200
    room = _post(client, owner, "/api/spaces", {"name": "Shared names"})
    invite = _post(client, owner, f"/api/spaces/{room['id']}/invites")
    _post(client, newcomer, "/api/spaces/join", invite)

    scoped = {**newcomer, "X-Space-Id": str(room["id"])}
    listed = client.get("/api/members", headers=scoped).json()
    member = next(row for row in listed if row["name"] == "妈妈（2）")
    changed = client.patch(f"/api/members/{member['id']}", headers=scoped, json={"name": "妈妈在这里"})
    assert changed.status_code == 200
    assert changed.json()["name"] == "妈妈在这里"

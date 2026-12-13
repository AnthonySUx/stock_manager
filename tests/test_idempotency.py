"""Retry and expected quantity contract."""

from concurrent.futures import ThreadPoolExecutor
from datetime import timedelta
from threading import Barrier
from uuid import uuid4

import pytest
from sqlalchemy import create_engine, select
from sqlalchemy.pool import NullPool
from sqlalchemy.orm import Session

from stock_manager.api.db import get_session
from stock_manager.api.models import ActivityLog, Item, Meal, MealEntry, Recipe, utcnow
from tests.helpers import make_item_create_payload
from tests.test_accounts import bearer, credentials, register
from tests.test_intake import _category, _confirmed
from tests.test_meals import _meal
from tests.test_space_isolation import _shared_space


def key():
    return {"Idempotency-Key": str(uuid4())}


def repeat(client, path, body=None, *, method="POST", headers=None):
    headers = dict(headers or {})
    if "Idempotency-Key" not in headers:
        headers.update(key())
    options = {"headers": headers, "json": body}
    first = client.request(method, path, **options)
    assert first.is_success, first.text
    second = client.request(method, path, **options)
    assert second.status_code == first.status_code, second.text
    assert second.json() == first.json()
    assert second.headers.get("Idempotency-Replayed") == "true"
    return first.json()


@pytest.fixture
def stock(client, db_session):
    return client.post("/api/items", json=make_item_create_payload(
        category_id=_category(db_session), quantity_value=5,
    )).json()


def test_consume(client, db_session, stock):
    path = f"/api/items/{stock['id']}/consume"
    before = db_session.query(ActivityLog).count()
    assert repeat(client, path, {"quantity": 2})["quantity_value"] == 3
    assert db_session.query(ActivityLog).count() == before + 1
    assert repeat(client, path, {"quantity": 2})["quantity_value"] == 1
    assert client.get(f"/api/items/{stock['id']}").json()["quantity_value"] == 1


@pytest.fixture
def consumed_path(client, stock):
    path = f"/api/items/{stock['id']}"
    consumed = client.post(path + "/consume", json={"quantity": 5})
    assert consumed.json()["status"] == "consumed"
    return path


def test_restore_consumed_quantity(client, consumed_path):
    result = client.patch(consumed_path, json={"quantity_value": 5, "expected_quantity_value": 0})
    assert result.status_code == 200
    assert result.json()["quantity_value"] == 5
    assert result.json()["status"] == "active"


def test_restore_consumed_quantity_conflict(client, consumed_path):
    result = client.patch(consumed_path, json={"quantity_value": 5, "expected_quantity_value": 1})
    assert result.status_code == 409
    assert result.json()["code"] == "item_quantity_changed"
    assert result.json()["params"] == {"quantity": 0, "unit": "瓶"}
    assert client.get(consumed_path).json()["status"] == "consumed"


def test_restore_consumed_quantity_replay(client, db_session, consumed_path):
    before = db_session.query(ActivityLog).count()
    body = {"quantity_value": 5, "expected_quantity_value": 0}
    assert repeat(client, consumed_path, body, method="PATCH")["quantity_value"] == 5
    assert db_session.query(ActivityLog).count() == before + 1


def test_done_restock_still_rejects_quantity_patch(client, db_session):
    row = client.post("/api/restock", json={
        "name": "a", "category_id": _category(db_session), "quantity_value": 2,
    }).json()
    path = f"/api/restock/{row['id']}"
    assert client.post(path + "/done", json={"purchased_quantity": 2, "location": "A"}).is_success
    result = client.patch(path, json={"quantity_value": 5, "expected_quantity_value": 2})
    assert result.status_code == 409
    assert result.json()["code"] == "restock_already_done"


def test_restock_partial(client, db_session):
    row = repeat(client, "/api/restock", {
        "name": "a", "category_id": _category(db_session), "quantity_value": 6,
    })
    path = f"/api/restock/{row['id']}"
    result = repeat(client, path + "/done", {
        "purchased_quantity": 2, "remaining_action": "keep", "location": "A",
    })
    assert result["remaining_quantity"] == 4
    assert client.get(path).json()["quantity_value"] == 4
    assert db_session.query(Item).count() == 1


def test_creates_and_cook(client, db_session):
    repeat(client, "/api/members", {"name": "B", "color": "#123456"})
    category = repeat(client, "/api/categories", {"name": "New", "recipe_usage": "always"})
    repeat(client, "/api/items", make_item_create_payload(category_id=category["id"]))
    recipe = repeat(client, "/api/recipes", {
        "title": "Soup", "category": "soup", "ingredients": [{"ingredient_name": "Tomato"}],
    })
    repeat(client, f"/api/recipes/{recipe['id']}/cook", {"consume_items": []})
    repeat(client, "/api/intake/confirm", {
        "items": [_confirmed(db_session)], "defaults": {"owner": "me", "location": "A"},
    })
    base = Recipe(title="base", source_type="howtocook", source_name="base", space_id=None)
    db_session.add(base)
    db_session.commit()
    repeat(client, f"/api/recipes/{base.id}/fork")
    repeat(client, f"/api/recipes/{recipe['id']}/fork")


def test_invalid_reuse_and_retry(client, stock):
    path = f"/api/items/{stock['id']}/consume"
    for invalid in ("bad", "", uuid4().hex):
        assert client.post(path, headers={"Idempotency-Key": invalid}, json={"quantity": 2}).json()["code"] == "idempotency_key_invalid"
    assert client.get("/api/items", headers={"Idempotency-Key": "bad"}).is_success
    headers = key()
    assert client.post(path, headers=headers, json={"quantity": 8}).status_code == 422
    assert client.post(path, headers=headers, json={"quantity": 2}).is_success
    for url, data in [(path.replace("/consume", "0/consume"), {"quantity": 2}),
                      (path, {"quantity": 3})]:
        assert client.post(url, headers=headers, json=data).json()["code"] == "idempotency_key_reused"
    raw = client.post(path, content='{"quantity": 2}', headers={**headers, "Content-Type": "application/json"})
    assert raw.json()["code"] == "idempotency_key_reused"
    assert client.post(path, headers=headers, json={"quantity": -1}).status_code == 422


@pytest.mark.parametrize("kind", ["items", "restock"])
def test_conflict_and_retry(client, stock, kind):
    row = stock if kind == "items" else client.post("/api/restock", json={"name": "A", "quantity_unit": "瓶"}).json()
    path = f"/api/{kind}/{row['id']}"
    old = row["quantity_value"]
    response = client.patch(path, json={"quantity_value": 1, "expected_quantity_value": 6, "notes": "rejected"})
    assert response.status_code == 409
    assert response.json()["params"] == {"quantity": old, "unit": "瓶"}
    assert response.json()["code"] == ("item_quantity_changed" if kind == "items" else "restock_quantity_changed")
    assert client.get(path).json()["notes"] != "rejected"
    repeat(client, path, {"quantity_value": 1.234, "expected_quantity_value": old}, method="PATCH")
    repeat(client, path, {"quantity_value": 3, "expected_quantity_value": 1.2344}, method="PATCH")
    assert client.patch(path, json={"notes": "OK", "expected_quantity_value": 8}).is_success
    assert client.patch(path, json={"expected_quantity_value": 7}).status_code == 400
    response = client.patch(path, json={"quantity_value": 1, "expected_quantity_value": None})
    assert response.status_code == (422 if kind == "items" else 409)


@pytest.mark.parametrize("db_engine", ["file"], indirect=True)
def test_concurrent(client, db_engine, db_session, stock):
    db_session.rollback()
    barrier = Barrier(2)
    headers = key()

    # 共享测试引擎在 MySQL 上也可能使用 StaticPool，两个请求必须各占一个连接。
    engine = db_engine if db_engine.dialect.name == "sqlite" else create_engine(db_engine.url, poolclass=NullPool)

    def session():
        with Session(engine, autoflush=False) as db:
            barrier.wait(timeout=10)
            yield db

    client.app.dependency_overrides[get_session] = session

    def consume():
        return client.post(f"/api/items/{stock['id']}/consume", json={"quantity": 2}, headers=headers)

    with ThreadPoolExecutor(max_workers=2) as pool:
        responses = list(pool.map(lambda _: consume(), range(2)))
    assert any(r.status_code == 200 for r in responses)
    assert all(r.status_code == 200 or r.json()["code"] == "request_already_applied" for r in responses)
    assert db_session.get(Item, stock["id"]).quantity_value == 3


def test_response_failure_and_expiry(client, db_session, stock, monkeypatch):
    from stock_manager.api import idempotency as idem
    path = f"/api/items/{stock['id']}/consume"
    headers = key()
    with monkeypatch.context() as patch:
        def fail(*args):
            raise RuntimeError("storage failed")
        patch.setattr(idem, "_save_response", fail)
        assert client.post(path, headers=headers, json={"quantity": 2}).is_success
    retry = client.post(path, headers=headers, json={"quantity": 2})
    assert retry.status_code == 409 and retry.json()["code"] == "request_already_applied"
    assert db_session.get(Item, stock["id"]).quantity_value == 3
    record = db_session.scalar(select(idem.WriteReceipt))
    record.created_at = utcnow() - timedelta(days=8)
    db_session.commit()
    assert client.post(path, headers=headers, json={"quantity": 1}).json()["quantity_value"] == 2
    record = db_session.scalar(select(idem.WriteReceipt))
    record.created_at = utcnow() - timedelta(days=8)
    db_session.commit()
    client.app.state.ai_jobs.prune()
    assert db_session.query(idem.WriteReceipt).count() == 0


def test_rollback(client, db_session, stock, monkeypatch):
    from stock_manager.api import services
    from stock_manager.api.models import WriteReceipt
    path = f"/api/items/{stock['id']}/consume"
    headers = key()
    with monkeypatch.context() as patch:
        def fail(*args, **kwargs):
            assert db_session.query(WriteReceipt).count() == 1
            raise RuntimeError("fail after deduction")
        patch.setattr(services, "_add_stock_to_restock", fail)
        with pytest.raises(RuntimeError, match="fail after deduction"):
            client.post(path, headers=headers, json={"quantity": 5, "add_to_restock": True})
    assert db_session.query(WriteReceipt).count() == 0
    assert client.post(path, headers=headers, json={"quantity": 5}).is_success


def test_account_space_and_cross_space_permissions(client, db_session):
    from stock_manager.api.models import WriteReceipt
    keys = credentials()
    guest = bearer(register(client, "guest@example.test", **keys).json()["token"])
    owner = bearer(register(client, "owner@example.test", **credentials()).json()["token"])
    personal = client.get("/api/spaces", headers=guest).json()[0]["id"]
    source = {**guest, "X-Space-Id": str(personal)}
    target, shared = _shared_space(client, guest, owner)
    other = {**owner, "X-Space-Id": str(target)}
    cat = client.post("/api/categories", headers=source, json={"name": "Cat", "recipe_usage": "always"}).json()
    stock = client.post("/api/items", headers=source, json=make_item_create_payload(category_id=cat["id"])).json()
    recipe = client.post("/api/recipes", headers=source, json={
        "title": "Soup", "category": "soup", "ingredients": [{"ingredient_name": "a"}],
    }).json()
    repeat(client, f"/api/items/{stock['id']}/move", {"target_space_id": target, "location": "A"}, headers=source)
    moved = client.patch(f"/api/items/{stock['id']}", headers=source, json={
        "quantity_value": 5, "expected_quantity_value": 0,
    })
    assert moved.status_code == 409
    assert moved.json()["code"] == "item_not_movable"
    copy_key = {**source, **key()}
    def copy():
        return client.post(f"/api/recipes/{recipe['id']}/copy", headers=copy_key, json={"target_space_id": target})
    created = copy()
    assert created.status_code == 201
    replay = copy()
    assert replay.json() == created.json() and replay.headers["Idempotency-Replayed"] == "true"
    path = "/api/restock"
    k = key()
    def create(headers):
        return client.post(path, json={"name": "A"}, headers={**headers, **k})
    assert create(source).is_success and create(shared).is_success
    assert create(other).json()["code"] == "idempotency_key_reused"
    assert client.post(f"/api/spaces/{target}/leave", headers=guest).is_success
    assert create(shared).status_code == 404
    assert copy().status_code == 404
    assert client.request("DELETE", "/api/account", headers=guest, json={"auth_key": keys["auth_key"]}).is_success
    assert db_session.execute(select(WriteReceipt.__table__)).all() == []
    assert create(other).is_success
    assert client.post(f"/api/spaces/{target}/leave", headers=owner).is_success
    assert db_session.execute(select(WriteReceipt.__table__)).all() == []


def test_meal_creation_and_entries(client, db_session):
    before = db_session.query(ActivityLog).count()
    meal = repeat(client, "/api/meals", {"date": "2026-11-29", "slot": "dinner"})
    assert db_session.query(Meal).count() == 1
    assert db_session.query(ActivityLog).count() == before + 1

    path = f"/api/meals/{meal['id']}/entries"
    for count in (1, 2):
        repeat(client, path, {"text": "Soup"})
        assert db_session.query(MealEntry).filter_by(meal_id=meal["id"]).count() == count
        assert db_session.query(ActivityLog).count() == before + 1 + count


def test_failed_meal_entry_releases_key(client):
    path = f"/api/meals/{_meal(client)['id']}/entries"
    headers = key()
    failed = client.post(path, headers=headers, json={"recipe_id": 999})
    assert (failed.status_code, failed.json()["code"]) == (422, "meal_entry_invalid")
    meal = repeat(client, path, {"text": "Soup"}, headers=headers)
    assert [entry["title"] for entry in meal["entries"]] == ["Soup"]


def test_meal_copy_rechecks_destination_membership(client):
    guest = bearer(register(client, "guest@example.test", **credentials()).json()["token"])
    owner = bearer(register(client, "owner@example.test", **credentials()).json()["token"])
    personal = client.get("/api/spaces", headers=guest).json()[0]["id"]
    source = {**guest, "X-Space-Id": str(personal)}
    target, shared = _shared_space(client, guest, owner)
    meal = _meal(client, [{"text": "Soup"}], headers=source)
    path = f"/api/meals/{meal['id']}/copy"
    headers = {**source, **key()}
    body = {"target_space_id": target}
    copied = repeat(client, path, body, headers=headers)
    dates = {"from": copied["date"], "to": copied["date"]}
    meals = client.get("/api/meals", headers=shared, params=dates).json()
    assert [row["id"] for row in meals] == [copied["id"]]
    assert client.post(f"/api/spaces/{target}/leave", headers=guest).is_success
    assert client.post(path, headers=headers, json=body).status_code == 404


def test_meal_status_ignores_invalid_key(client):
    path = f"/api/meals/{_meal(client)['id']}/status"
    result = client.post(path, headers={"Idempotency-Key": "invalid"}, json={"status": "done"})
    assert result.status_code == 200
    assert result.json()["status"] == "done"

"""做饭时「正在用」的提示（#282）：谁在用多少、怎么消失、核对时怎么扣。"""

from datetime import timedelta
from uuid import uuid4

import pytest
from sqlalchemy import select

from stock_manager.api.models import ActivityLog, Item, StockHold, utcnow
from stock_manager.api.stock_hold_services import prune_holds
from tests.test_cook_preview import _ingredient, _recipe, _stock
from tests.test_idempotency import key, repeat
from tests.test_space_isolation import _shared_space, worlds  # noqa: F401
from tests.test_wishes import _member


def _line(item, quantity=3, *, dish=0, recipe=None):
    return {"dish_index": dish, "recipe_id": recipe, "item_id": item, "quantity": quantity}


def _hold(client, *lines, cook=None, headers=None, **fields):
    cook = cook or str(uuid4())
    response = client.put(f"/api/stock-holds/{cook}", headers=headers, json={"lines": lines, **fields})
    assert response.status_code == 200, response.text
    return cook, response.json()


def _in_use(client, item, headers=None):
    response = client.get(f"/api/items/{item}", headers=headers)
    assert response.status_code == 200, response.text
    return [(entry["member"] and entry["member"]["name"], entry["quantity"]) for entry in response.json()["in_use"]]


def _preview(client, *recipes, cook=None):
    response = client.post("/api/recipes/cook-preview", json={"recipe_ids": recipes, "cook_id": cook})
    assert response.status_code == 200, response.text
    return response.json()


def test_hint_names_the_cook_and_keeps_stock(client, db_session):
    egg = _stock(client, db_session, quantity=6)
    _, headers = _member(client, "小明")
    logged = db_session.query(ActivityLog).count()
    cook, body = _hold(client, _line(egg, 2), _line(egg, 1, dish=1), headers=headers)

    assert body["cook_id"] == cook and [line["quantity"] for line in body["lines"]] == [2, 1]
    for path in ("/api/items", "/api/items/search?keyword=鸡蛋"):
        row, = client.get(path).json()
        assert row["quantity_value"] == 6
        entry, = row["in_use"]
        assert (entry["cook_id"], entry["member"]["name"], entry["quantity"]) == (cook, "小明", 3)
    assert db_session.query(ActivityLog).count() == logged


def test_replacing_renews_and_keeps_the_cook(client, db_session):
    egg, tomato = _stock(client, db_session), _stock(client, db_session, "番茄")
    _, cook_headers = _member(client, "小明")
    _, other = _member(client, "小红")
    cook, _ = _hold(client, _line(egg), headers=cook_headers)
    db_session.query(StockHold).update({"expires_at": utcnow() + timedelta(minutes=1)})
    db_session.commit()

    _hold(client, _line(egg, 1), _line(tomato, 2), cook=cook, headers=other)
    assert (_in_use(client, egg), _in_use(client, tomato)) == ([("小明", 1)], [("小明", 2)])
    db_session.expire_all()
    assert all(hold.expires_at > utcnow() + timedelta(hours=5) for hold in db_session.scalars(select(StockHold)))

    _hold(client, _line(tomato, 2), cook=cook)
    assert (_in_use(client, egg), _in_use(client, tomato)) == ([], [("小明", 2)])


def test_retry_counts_once_and_does_not_restore_released_amounts(client, db_session):
    egg = _stock(client, db_session)
    path, headers = f"/api/stock-holds/{uuid4()}", key()
    repeat(client, path, {"lines": [_line(egg)]}, method="PUT", headers=headers)
    assert _in_use(client, egg) == [(None, 3)]
    for _ in range(2):
        assert client.delete(path).status_code == 204
    # 迟到的重试只重放旧响应，不会把已经去掉的提示加回来。
    repeated = client.put(path, headers=headers, json={"lines": [_line(egg)]})
    assert repeated.headers["Idempotency-Replayed"] == "true"
    assert _in_use(client, egg) == []


def test_expired_hint_disappears_and_is_pruned(client, db_session):
    egg = _stock(client, db_session, quantity=3)
    recipe = _recipe(client, _ingredient(quantity="3"))
    _hold(client, _line(egg))
    db_session.query(StockHold).update({"expires_at": utcnow() - timedelta(seconds=1)})
    db_session.commit()
    assert _in_use(client, egg) == []
    assert _preview(client, recipe)["shortages"] == []
    prune_holds(db_session, utcnow())
    db_session.commit()
    assert db_session.query(StockHold).count() == 0


def test_preview_uses_only_what_others_left(client, db_session):
    egg = _stock(client, db_session, quantity=6)
    recipe = _recipe(client, _ingredient(quantity="4"))
    cook, _ = _hold(client, _line(egg, 4))

    preview = _preview(client, recipe)
    suggestion, = preview["recipes"][0]["suggestions"]
    assert suggestion["available_quantity"] == 2
    assert suggestion["allocations"] == [{"item_id": egg, "quantity": 2}]
    shortage, = preview["shortages"]
    assert (shortage["total_available"], shortage["total_in_use"], shortage["total_missing"]) == (2, 4, 2)

    own = _preview(client, recipe, cook=cook)
    assert own["shortages"] == []
    assert own["recipes"][0]["suggestions"][0]["available_quantity"] == 6


def test_preview_when_everything_is_in_use(client, db_session):
    egg = _stock(client, db_session, quantity=2)
    recipe = _recipe(client, _ingredient(quantity="1"))
    # 占用超过现有数量时，可用量是 0，不会变成负数。
    _hold(client, _line(egg, 5))
    preview = _preview(client, recipe)
    assert preview["recipes"][0]["unmatched_ingredients"] == ["鸡蛋"]
    shortage, = preview["shortages"]
    assert (shortage["total_available"], shortage["total_in_use"], shortage["total_missing"]) == (0, 2, 1)


@pytest.mark.parametrize("with_index", [True, False])
def test_finishing_a_dish_releases_only_that_dish(client, db_session, with_index):
    egg = _stock(client, db_session, quantity=6)
    first, second = _recipe(client, _ingredient()), _recipe(client, _ingredient())
    cook, _ = _hold(client, _line(egg, 2, recipe=first), _line(egg, 1, dish=1, recipe=second))
    response = client.post(f"/api/recipes/{first}/cook", json={
        "consume_items": [{"item_id": egg, "quantity": 2}], "cook_id": cook, **({"dish_index": 0} if with_index else {}),
    })
    assert response.status_code == 200, response.text
    assert client.get(f"/api/items/{egg}").json()["quantity_value"] == 4
    assert _in_use(client, egg) == [(None, 1)]


def test_same_recipe_twice_is_released_one_serving_at_a_time(client, db_session):
    egg = _stock(client, db_session, quantity=6)
    recipe = _recipe(client, _ingredient())
    cook, _ = _hold(client, _line(egg, 2, recipe=recipe), _line(egg, 3, dish=1, recipe=recipe))
    client.post(f"/api/recipes/{recipe}/cook", json={"cook_id": cook, "dish_index": 1})
    assert _in_use(client, egg) == [(None, 2)]


def test_failed_deduction_keeps_the_hint(client, db_session):
    egg = _stock(client, db_session, quantity=2)
    recipe = _recipe(client, _ingredient())
    cook, _ = _hold(client, _line(egg, 2, recipe=recipe))
    response = client.post(f"/api/recipes/{recipe}/cook", json={
        "consume_items": [{"item_id": egg, "quantity": 5}], "cook_id": cook, "dish_index": 0,
    })
    assert response.json()["code"] == "cook_nothing_consumed"
    assert _in_use(client, egg) == [(None, 2)]


def test_dish_index_needs_a_cook(client):
    recipe = _recipe(client, _ingredient())
    assert client.post(f"/api/recipes/{recipe}/cook", json={"dish_index": 0}).status_code == 422


def test_hint_never_blocks_stock_changes(client, db_session):
    egg = _stock(client, db_session, quantity=6)
    path = f"/api/items/{egg}"
    _hold(client, _line(egg, 5))
    assert client.post(f"{path}/consume", json={"quantity": 4}).json()["quantity_value"] == 2
    assert _in_use(client, egg) == [(None, 5)]
    # 单位变了，原来的数字不再有意义。
    assert client.patch(path, json={"quantity_unit": "盒"}).json()["in_use"] == []
    assert client.patch(path, json={"quantity_unit": "个"}).json()["in_use"][0]["quantity"] == 5
    assert client.delete(path).status_code == 200
    assert client.get("/api/items").json() == []
    assert client.post(f"/api/trash/item/{egg}/restore").is_success
    assert _in_use(client, egg) == [(None, 5)]
    # 彻底删除库存时，提示跟着清掉。
    db_session.delete(db_session.get(Item, egg))
    db_session.commit()
    assert db_session.query(StockHold).count() == 0


def test_missing_stock_is_skipped(client, db_session):
    egg, gone = _stock(client, db_session), _stock(client, db_session, "番茄")
    client.delete(f"/api/items/{gone}")
    _, body = _hold(client, _line(egg), _line(gone))
    assert [line["item_id"] for line in body["lines"]] == [egg]
    _, body = _hold(client, _line(gone))
    assert (body["lines"], body["expires_at"]) == ([], None)


def test_request_validation(client, db_session):
    egg = _stock(client, db_session)
    path = f"/api/stock-holds/{uuid4()}"
    for body in (
        {"lines": [_line(egg), _line(egg)]}, {"lines": [_line(egg, 0)]}, {"lines": [_line(egg, dish=-1)]}, {},
    ):
        assert client.put(path, json=body).status_code == 422
    assert client.put("/api/stock-holds/not-a-uuid", json={"lines": []}).status_code == 422
    assert client.put(path, json={"lines": [_line(egg, recipe=999)]}).json()["code"] == "recipe_not_found"
    assert client.put(path, json={"lines": [_line(egg)], "meal_id": 999}).status_code == 404


def test_members_share_the_hint_and_other_spaces_do_not(worlds):  # noqa: F811
    client, _, _, alpha, source, _, beta = worlds
    shared, guest = _shared_space(client, alpha, beta)
    owner = {**beta, "X-Space-Id": str(shared)}
    moved = client.post(f"/api/items/{source['item_id']}/move", headers=alpha, json={
        "target_space_id": shared, "location": "Counter", "quantity_value": 1,
    })
    assert moved.status_code == 201, moved.text
    item = moved.json()["id"]
    cook, _ = _hold(client, _line(item, 1), headers=owner)
    assert _in_use(client, item, guest) == _in_use(client, item, owner) != []

    # 别的空间：看不到、占不了，也去不掉。
    assert client.get("/api/items", headers=alpha).json()[0]["in_use"] == []
    _, body = _hold(client, _line(item, 1), headers=alpha)
    assert body["lines"] == []
    assert client.delete(f"/api/stock-holds/{cook}", headers=alpha).status_code == 204
    assert len(_in_use(client, item, guest)) == 1


def test_moving_stock_leaves_the_hint_behind(worlds):  # noqa: F811
    client, _, _, alpha, source, _, beta = worlds
    shared, _ = _shared_space(client, alpha, beta)
    _hold(client, _line(source["item_id"], 1), headers=alpha)
    moved = client.post(f"/api/items/{source['item_id']}/move", headers=alpha, json={
        "target_space_id": shared, "location": "Counter",
    })
    assert moved.status_code == 201 and moved.json()["in_use"] == []

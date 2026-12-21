"""边界条件复现（审查用，未修复前标为 xfail）。

修好对应问题后，去掉 xfail 标记，测试应当直接通过。
长度和整数越界几项在 MySQL 上会变成 500（DataError），在 SQLite 上会被静默写入；
两种情况都不是期望的 422，所以这里统一按 422 断言。
"""

import pytest

BUG = pytest.mark.xfail(strict=True, reason="已确认的边界问题，待修复")


def _category_id(client):
    return client.get("/api/categories").json()[0]["id"]


def _recipe(**overrides):
    payload = {"title": "测试菜", "category": "soup", "ingredients": [], "steps": []}
    payload.update(overrides)
    return payload


@BUG
def test_intake_confirm_checks_unit_against_matched_restock(client):
    category = _category_id(client)
    restock = client.post("/api/restock", json={
        "name": "米", "category_id": category, "quantity_value": 500, "quantity_unit": "g",
    }).json()
    response = client.post("/api/intake/confirm", json={"defaults": {"location": "柜子"}, "items": [{
        "temporary_id": "cand_0000000a", "name": "米", "category_id": category,
        "quantity_value": 2, "quantity_unit": "kg", "unopened_expiration_date": "infinite",
        "matched_restock_id": restock["id"], "restock_action": "partial",
    }]})
    after = client.get(f"/api/restock/{restock['id']}").json()
    # 现状：买了 2 kg，清单上留下「498 g」待买。
    assert response.status_code == 422 or after["quantity_value"] == 500


@BUG
def test_restock_done_rejects_location_over_100_chars(client):
    category = _category_id(client)
    restock = client.post("/api/restock", json={
        "name": "米", "category_id": category, "quantity_value": 1, "quantity_unit": "袋",
    }).json()
    response = client.post(f"/api/restock/{restock['id']}/done", json={
        "purchased_quantity": 1, "location": "x" * 150,
    })
    assert response.status_code == 422


@BUG
def test_member_position_out_of_int_range(client):
    member = client.post("/api/members", json={"name": "A", "color": "#000000"}).json()
    response = client.patch(f"/api/members/{member['id']}", json={"position": 2**40})
    assert response.status_code == 422


@BUG
def test_category_sort_order_out_of_int_range(client):
    response = client.post("/api/categories", json={"name": "越界", "sort_order": 2**40})
    assert response.status_code == 422


@BUG
@pytest.mark.parametrize("ingredient", [
    {"ingredient_name": "x" * 300},
    {"ingredient_name": "盐", "unit": "u" * 80},
    {"ingredient_name": "盐", "quantity": "1" * 150},
    {"ingredient_name": "盐", "sort_order": 2**40},
])
def test_recipe_ingredient_fields_are_bounded(client, ingredient):
    response = client.post("/api/recipes", json=_recipe(ingredients=[ingredient]))
    assert response.status_code == 422


@BUG
@pytest.mark.parametrize("overrides", [
    {"cook_time_minutes": 2**40},
    {"cook_time_minutes": -5},
    {"steps": [{"step_number": 2**40, "instruction": "炒"}]},
])
def test_recipe_integer_fields_are_bounded(client, overrides):
    response = client.post("/api/recipes", json=_recipe(**overrides))
    assert response.status_code == 422


@BUG
def test_blank_ingredient_name_is_rejected(client):
    # 现状：空白食材名能存进菜谱，「缺料加入清单」后清单里出现一条空白的待买项。
    response = client.post("/api/recipes", json=_recipe(ingredients=[{"ingredient_name": "  ", "quantity": "2"}]))
    assert response.status_code == 422


@BUG
def test_zeroing_stock_detects_concurrent_change(client):
    """iOS 把数量改成 0 时发的请求（Store+Sync.swift:196-210）：
    数量 0 不进 PATCH，只发 consume(quantity=旧数量, expected_quantity_unit=单位)。
    """
    from tests.helpers import make_item_create_payload

    item = client.post("/api/items", json=make_item_create_payload(
        category_id=_category_id(client), quantity_value=2,
    )).json()
    # 家人在另一台设备上把 2 改成 3（这台手机还没刷新，仍以为是 2）。
    client.patch(f"/api/items/{item['id']}", json={
        "quantity_value": 3, "expected_quantity_value": 2, "expected_quantity_unit": item["quantity_unit"],
    })
    # 这台手机：用户把 2 改成 0。
    response = client.post(f"/api/items/{item['id']}/consume", json={
        "quantity": 2, "expected_quantity_unit": item["quantity_unit"],
    })
    after = client.get(f"/api/items/{item['id']}").json()
    # 现状：200，服务器剩 1，手机显示 0，没有冲突提示。改其他数量时同样情况会得到 409。
    assert response.status_code == 409 or after["quantity_value"] == 0

"""Combined previews share stock quantities without recording a cook."""

from datetime import date, timedelta

import pytest

from stock_manager.api.category_services import get_category_by_slug
from stock_manager.api.models import Item, RecipeUsageHistory
from tests.helpers import make_item_create_payload


def _stock(client, db, name="鸡蛋", quantity=10, unit="个", expires_in=60):
    expiration = (date.today() + timedelta(days=expires_in)).isoformat()
    response = client.post("/api/items", json=make_item_create_payload(
        name=name,
        category_id=get_category_by_slug(db, "vegetables").id,
        quantity_value=quantity,
        quantity_unit=unit,
        unopened_expiration_date=expiration,
        current_expiration_date=expiration,
    ))
    assert response.status_code == 201, response.text
    return response.json()["id"]


def _ingredient(name="鸡蛋", quantity="2", unit="个", **flags):
    return {"ingredient_name": name, "quantity": quantity, "unit": unit, **flags}


def _recipe(client, *ingredients):
    response = client.post("/api/recipes", json={
        "title": "测试菜", "category": "vegetable_dish", "ingredients": ingredients,
    })
    assert response.status_code == 201, response.text
    return response.json()["id"]


def _preview(client, *recipe_ids):
    response = client.post("/api/recipes/cook-preview", json={"recipe_ids": recipe_ids})
    assert response.status_code == 200, response.text
    return response.json()


@pytest.mark.parametrize("stock, second_quantity, missing", [(10, 3, 0), (3, 1, 2)])
def test_shared_stock_and_shortage(client, db_session, stock, second_quantity, missing):
    batch = _stock(client, db_session, quantity=stock)
    second = _recipe(client, _ingredient(quantity="3"))
    first = _recipe(client, _ingredient())
    history_count = db_session.query(RecipeUsageHistory).count()

    preview = _preview(client, first, second)
    assert [recipe["recipe_id"] for recipe in preview["recipes"]] == [first, second]
    a, b = [recipe["suggestions"][0] for recipe in preview["recipes"]]
    assert (a["available_quantity"], b["available_quantity"]) == (stock, stock - 2)
    assert a["allocations"] == [{"item_id": batch, "quantity": 2}]
    assert b["allocations"] == [{"item_id": batch, "quantity": second_quantity}]
    assert b["needs_user_input"] is bool(missing)
    assert preview["shortages"] == ([
        {"name": "鸡蛋", "unit": "个", "total_needed": 5, "total_available": stock,
         "total_missing": missing, "recipe_ids": [first, second]}
    ] if missing else [])
    assert db_session.get(Item, batch).quantity_value == stock
    assert db_session.query(RecipeUsageHistory).count() == history_count


def test_batches_are_used_in_expiration_order_after_refresh(client, db_session):
    later = _stock(client, db_session, quantity=5)
    sooner = _stock(client, db_session, quantity=1, expires_in=10)
    earliest = _stock(client, db_session, quantity=1, expires_in=1)
    db_session.get(Item, earliest).status = "active"
    db_session.commit()
    first = _recipe(client, _ingredient())
    second = _recipe(client, _ingredient())

    a, b = _preview(client, first, second)["recipes"]
    assert a["suggestions"][0]["status"] == "expiring soon"
    assert a["suggestions"][0]["allocations"] == [
        {"item_id": earliest, "quantity": 1}, {"item_id": sooner, "quantity": 1},
    ]
    assert b["suggestions"][0]["allocations"] == [{"item_id": later, "quantity": 2}]


@pytest.mark.parametrize("quantity", ["2", "适量"])
def test_batch_used_once_per_recipe_and_reusable_later(client, db_session, quantity):
    batch = _stock(client, db_session)
    first = _recipe(client, _ingredient(quantity=quantity), _ingredient())
    second = _recipe(client, _ingredient())

    a, b = _preview(client, first, second)["recipes"]
    assert [entry["item_id"] for entry in a["suggestions"]] == [batch]
    assert a["unmatched_ingredients"] == ["鸡蛋"]
    assert b["suggestions"][0]["item_id"] == batch
    assert b["suggestions"][0]["available_quantity"] == (8 if quantity == "2" else 10)


@pytest.mark.parametrize("ingredients", [
    [_ingredient(), _ingredient("土豆"), _ingredient("水")],
    [_ingredient(quantity="适量"), _ingredient()],
    [_ingredient(quantity="500", unit="克")],
    [],
])
def test_single_recipe_matches_consume_preview(client, db_session, ingredients):
    _stock(client, db_session, quantity=1)
    recipe = _recipe(client, *ingredients)
    consume_preview = client.get(f"/api/recipes/{recipe}/consume-preview")

    assert consume_preview.status_code == 200
    assert _preview(client, recipe)["recipes"] == [consume_preview.json()]


def test_missing_and_skipped_ingredients(client):
    recipe = _recipe(
        client, _ingredient("鸡蛋"), _ingredient("土豆", None),
        _ingredient("盐", is_seasoning=True), _ingredient("番茄", is_optional=True),
        _ingredient("水"),
    )
    preview = _preview(client, recipe)
    assert preview["recipes"][0]["suggestions"] == []
    assert preview["recipes"][0]["unmatched_ingredients"] == ["鸡蛋", "土豆"]
    assert preview["shortages"] == [
        {"name": "鸡蛋", "unit": "个", "total_needed": 2, "total_available": 0,
         "total_missing": 2, "recipe_ids": [recipe]},
        {"name": "土豆", "unit": "个", "total_needed": None, "total_available": 0,
         "total_missing": None, "recipe_ids": [recipe]},
    ]


def test_rounding_to_stock_precision_does_not_report_a_shortage(client, db_session):
    batch = _stock(client, db_session, quantity=1)
    recipe = _recipe(client, _ingredient(quantity="0.3333"))

    preview = _preview(client, recipe)

    assert preview["recipes"][0]["suggestions"][0]["allocations"] == [
        {"item_id": batch, "quantity": 0.333},
    ]
    assert preview["shortages"] == []


def test_shortage_uses_unit_parsed_from_quantity_text(client):
    recipe = _recipe(client, _ingredient("番茄", quantity="500克", unit=None))

    assert _preview(client, recipe)["shortages"] == [
        {"name": "番茄", "unit": "克", "total_needed": 500, "total_available": 0,
         "total_missing": 500, "recipe_ids": [recipe]},
    ]


def test_units_use_starting_stock_even_after_exhaustion(client, db_session):
    _stock(client, db_session, quantity=3)
    bag = _stock(client, db_session, quantity=1, unit="袋")
    grams = _recipe(client, _ingredient(quantity="500", unit="克"))
    first = _recipe(client, _ingredient(quantity="3"))
    second = _recipe(client, _ingredient(quantity="2", unit="pcs"))
    one_dish = _recipe(client, _ingredient(quantity="5"))

    preview = _preview(client, grams, first, second)
    for recipe in (preview["recipes"][0], preview["recipes"][2]):
        suggestion = recipe["suggestions"][0]
        assert suggestion["needs_user_input"] is True
        assert suggestion["allocations"] == []
    assert preview["recipes"][2]["suggestions"][0]["item_id"] == bag
    assert preview["shortages"] == [
        {"name": "鸡蛋", "unit": "个", "total_needed": 5, "total_available": 3,
         "total_missing": 2, "recipe_ids": [first, second]},
    ]
    preview = _preview(client, one_dish)
    assert preview["shortages"][0]["total_available"] == 3
    assert preview["shortages"][0]["total_missing"] == 2


def test_synonyms_share_stock_and_shortage(client, db_session):
    tomato = _stock(client, db_session, name="番茄", quantity=3)
    first = _recipe(client, _ingredient("番茄"))
    second = _recipe(client, _ingredient("西红柿"))

    preview = _preview(client, first, second)
    assert [recipe["suggestions"][0]["item_id"] for recipe in preview["recipes"]] == [
        tomato, tomato,
    ]
    assert preview["shortages"] == [
        {"name": "番茄", "unit": "个", "total_needed": 4, "total_available": 3,
         "total_missing": 1, "recipe_ids": [first, second]},
    ]


@pytest.mark.parametrize("ids", [[], list(range(1, 12)), [1, 1], [0], [-1]])
def test_invalid_ids(client, ids):
    response = client.post("/api/recipes/cook-preview", json={"recipe_ids": ids})
    assert response.status_code == 422
    assert response.json()["code"] == "validation_error"
    assert response.json()["detail"][0]["loc"] == ["body", "recipe_ids"]


def test_first_unknown_id_is_returned(client):
    recipe = _recipe(client)
    response = client.post("/api/recipes/cook-preview", json={
        "recipe_ids": [recipe, 99999, 99998],
    })
    assert response.status_code == 404
    assert response.json()["code"] == "recipe_not_found"
    assert response.json()["params"] == {"recipe_id": 99999}

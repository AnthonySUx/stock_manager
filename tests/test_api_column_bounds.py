"""请求边界与持久化列的契约测试，由 SQLite 和 MySQL 共用。"""

import pytest

from stock_manager.api import models, schemas
from stock_manager.api.dining_schemas import DiningNoteCreate, DiningNoteUpdate
from stock_manager.api.meal_schemas import MealCreate, MealEntryInput, MealUpdate
from stock_manager.api.photo_schemas import PhotoUpdate
from stock_manager.api.recipe_archive import ArchivePhotoInput, ArchiveRecipe
from stock_manager.api.recipe_schemas import IngredientInput, RecipeCreate, RecipeUpdate
from stock_manager.api.routers.accounts import AccountPatch, AccountResponse, LoginInput
from stock_manager.api.routers.members import MemberCreate, MemberUpdate
from stock_manager.api.routers.spaces import SpaceInput
from stock_manager.api.wish_schemas import WishCreate
from tests.helpers import make_restock_create_payload
from tests.test_recipe_photos import image_bytes


# 每对模型自动遍历同名字段；派生或经另一请求模型校验的值不在这里重复列出。
@pytest.mark.parametrize(("request_schema", "orm_model"), [
    (schemas.CategoryCreate, models.Category),
    (schemas.CategoryUpdate, models.Category),
    (schemas.ItemCreate, models.Item),
    (schemas.ItemUpdate, models.Item),
    (schemas.MoveRequest, models.Item),
    (schemas.RestockItemCreate, models.RestockItem),
    (schemas.RestockItemUpdate, models.RestockItem),
    (schemas.RestockDoneRequest, models.Item),
    (MemberCreate, models.HouseholdMember),
    (MemberUpdate, models.HouseholdMember),
    (RecipeCreate, models.Recipe),
    (RecipeUpdate, models.Recipe),
    (IngredientInput, models.RecipeIngredient),
    (ArchiveRecipe, models.Recipe),
    (ArchivePhotoInput, models.RecipePhoto),
    (PhotoUpdate, models.RecipePhoto),
    (DiningNoteCreate, models.DiningNote),
    (DiningNoteUpdate, models.DiningNote),
    (MealCreate, models.Meal),
    (MealUpdate, models.Meal),
    (MealEntryInput, models.MealEntry),
    (WishCreate, models.MealWish),
    (SpaceInput, models.Space),
    (AccountResponse, models.Account),
    (LoginInput, models.AccountSession),
    (AccountPatch, models.Account),
])
def test_request_strings_fit_their_columns(request_schema, orm_model):
    schema = request_schema.model_json_schema()
    for column in orm_model.__table__.columns:
        limit = getattr(column.type, "length", None)
        field = schema["properties"].get(column.name)
        if limit is None or field is None:
            continue
        # 创建时接受这个旧字段，但库存状态由服务器计算。
        if request_schema is schemas.ItemCreate and column.name == "status":
            continue
        for option in field.get("anyOf", [field]):
            if option.get("type") != "string":
                continue
            if "enum" in option:
                max_length = max(map(len, option["enum"]))
            else:
                max_length = option.get("maxLength")
            assert max_length is not None and max_length <= limit, (
                request_schema.__name__, orm_model.__name__, column.name, max_length, limit,
            )


def _assert_invalid(response, *loc):
    assert response.status_code == 422, response.text
    assert response.json()["code"] == "validation_error"
    assert response.json()["params"]["errors"][0]["loc"] == ["body", *loc]


def _recipe(client, **fields):
    result = client.post("/api/recipes", json={"title": "Soup", "category": "soup", **fields})
    assert result.status_code == 201, result.text
    return result.json()


def test_restock_completion_validates_location_before_writing(client):
    category = client.get("/api/categories").json()[0]["id"]
    original = client.post("/api/restock", json=make_restock_create_payload(
        name="Rice", category_id=category, quantity_value=1,
    )).json()
    path = f"/api/restock/{original['id']}"
    payload = {"purchased_quantity": 1, "location": "柜" * 101}

    _assert_invalid(client.post(f"{path}/done", json=payload), "location")
    assert client.get(path).json() == original
    assert client.get("/api/items").json() == []

    payload["location"] = "柜" * 100
    result = client.post(f"{path}/done", json=payload)
    assert result.status_code == 200, result.text
    assert client.get(f"/api/items/{result.json()['stock_item_id']}").json()["location"] == payload["location"]


@pytest.mark.parametrize("invalid", [2**40, -(2**31) - 1])
def test_member_position_validates_signed_column_range(client, invalid):
    original = client.post("/api/members", json={"name": "A", "color": "#000000"}).json()
    path = f"/api/members/{original['id']}"

    _assert_invalid(client.patch(path, json={"position": invalid}), "position")
    assert client.get("/api/members").json() == [original]

    for allowed in (-(2**31), 2**31 - 1):
        result = client.patch(path, json={"position": allowed})
        assert result.status_code == 200, result.text
        assert result.json()["position"] == allowed
    appended = client.post("/api/members", json={"name": "B", "color": "#FFFFFF"})
    assert appended.status_code == 201, appended.text
    assert [row["name"] for row in client.get("/api/members").json()] == ["A", "B"]


@pytest.mark.parametrize("invalid", [2**40, -(2**31) - 1])
def test_category_sort_order_validates_signed_column_range(client, invalid):
    path = "/api/categories"
    body = {"name": "Other soup", "sort_order": -(2**31)}
    created = client.post(path, json=body)
    assert created.status_code == 201, created.text
    assert created.json()["sort_order"] == body["sort_order"]
    detail = f"{path}/{created.json()['id']}"
    before = client.get(path).json()

    _assert_invalid(client.post(path, json={"name": "Too large", "sort_order": invalid}), "sort_order")
    _assert_invalid(client.patch(detail, json={"sort_order": invalid}), "sort_order")
    assert client.get(path).json() == before

    result = client.patch(detail, json={"sort_order": 2**31 - 1})
    assert result.status_code == 200, result.text
    assert result.json()["sort_order"] == 2**31 - 1


@pytest.mark.parametrize(("fields", "loc"), [
    ({"cook_time_minutes": 2**40}, ("cook_time_minutes",)),
    ({"cook_time_minutes": -5}, ("cook_time_minutes",)),
    ({"steps": [{"step_number": 2**40, "instruction": "Mix"}]}, ("steps", 0, "step_number")),
    ({"steps": [{"step_number": 0, "instruction": "Mix"}]}, ("steps", 0, "step_number")),
    ({"steps": [{"step_number": 1, "instruction": "🙂" * 16384}]}, ("steps", 0, "instruction")),
    ({"ingredients": [{"ingredient_name": "盐" * 256}]}, ("ingredients", 0, "ingredient_name")),
    ({"ingredients": [{"ingredient_name": " \t\u3000 "}]}, ("ingredients", 0, "ingredient_name")),
    ({"ingredients": [{"ingredient_name": "Salt", "normalized_name": "x" * 256}]}, ("ingredients", 0, "normalized_name")),
    ({"ingredients": [{"ingredient_name": "Salt", "quantity": "1" * 101}]}, ("ingredients", 0, "quantity")),
    ({"ingredients": [{"ingredient_name": "Salt", "unit": "克" * 51}]}, ("ingredients", 0, "unit")),
    ({"ingredients": [{"ingredient_name": "Salt", "sort_order": 2**40}]}, ("ingredients", 0, "sort_order")),
    ({"ingredients": [{"ingredient_name": "Salt", "sort_order": -1}]}, ("ingredients", 0, "sort_order")),
])
def test_recipe_write_rejects_invalid_fields_without_writing(client, fields, loc):
    path = "/api/recipes"
    original = _recipe(client, ingredients=[{"ingredient_name": "Pepper"}])
    detail = f"{path}/{original['id']}"
    before = client.get(path).json()

    _assert_invalid(client.post(path, json={"title": "Invalid", "category": "soup", **fields}), *loc)
    _assert_invalid(client.patch(detail, json={"title": "No change", **fields}), *loc)
    assert client.get(path).json() == before
    assert client.get(detail).json() == original


def test_recipe_write_saves_limit_values(client):
    max_integer = 2**31 - 1
    ingredient = {
        "ingredient_name": " " + "盐" * 255 + " ",
        "quantity": "1" * 100,
        "unit": "克" * 50,
        "sort_order": max_integer,
    }
    step = {"step_number": max_integer, "instruction": "🙂" * 16383 + "abc"}
    fields = {"cook_time_minutes": max_integer, "ingredients": [ingredient], "steps": [step]}
    created = _recipe(client, **fields)
    path = f"/api/recipes/{created['id']}"
    result = client.patch(path, json=fields)
    assert result.status_code == 200, result.text
    ingredient["ingredient_name"] = ingredient["ingredient_name"].strip()

    saved = client.get(path).json()
    assert saved["cook_time_minutes"] == max_integer
    assert {key: saved["ingredients"][0][key] for key in ingredient} == ingredient
    assert {key: saved["steps"][0][key] for key in step} == step


def test_legacy_recipe_remains_readable_and_blank_gaps_are_skipped(client, db_session):
    recipe = _recipe(client, ingredients=[
        {"ingredient_name": "Legacy"},
        {"ingredient_name": "Salt", "quantity": "1" + "克" * 51},
    ])
    stored = db_session.get(models.Recipe, recipe["id"])
    stored.cook_time_minutes = -5
    stored.ingredients[0].ingredient_name = " \t\u3000 "
    db_session.commit()
    path = f"/api/recipes/{recipe['id']}"

    response = client.get(path)
    assert response.status_code == 200, response.text
    assert response.json()["cook_time_minutes"] == -5
    assert response.json()["ingredients"][0]["ingredient_name"] == " \t\u3000 "
    response = client.post(f"{path}/missing-to-restock", json={})
    assert response.status_code == 200, response.text
    row, = client.get("/api/restock").json()
    assert row["name"] == "Salt"
    assert row["quantity_unit"] is None


@pytest.fixture
def media_client(tmp_path, monkeypatch, request):
    monkeypatch.setenv("MEDIA_DIR", str(tmp_path / "media"))
    return request.getfixturevalue("client")


@pytest.mark.parametrize("resource", ["restock", "recipes"])
def test_photo_position_is_bounded_and_allows_a_later_upload(media_client, resource):
    client = media_client
    if resource == "restock":
        row = client.post("/api/restock", json=make_restock_create_payload(name="Salt")).json()
    else:
        row = _recipe(client)
    photos = f"/api/{resource}/{row['id']}/photos"
    first = client.post(photos, files={"file": ("image.png", image_bytes())})
    assert first.status_code == 201, first.text
    photo_id = first.json()["id"]
    detail = f"/api/note-photos/{photo_id}" if resource == "restock" else f"{photos}/{photo_id}"
    before = client.get(photos).json()

    for invalid in (-1, 2**40):
        _assert_invalid(client.patch(detail, json={"position": invalid}), "position")
    assert client.get(photos).json() == before

    result = client.patch(detail, json={"position": 2**31 - 1})
    assert result.status_code == 200, result.text
    assert result.json()["position"] == 2**31 - 1
    appended = client.post(photos, files={"file": ("image.png", image_bytes(color="blue"))})
    assert appended.status_code == 201, appended.text
    saved = client.get(photos).json()
    rows = saved if resource == "restock" else saved["photos"]
    assert [row["id"] for row in rows] == [photo_id, appended.json()["id"]]

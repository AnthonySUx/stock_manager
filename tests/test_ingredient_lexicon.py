import json
from pathlib import Path

import pytest
from sqlalchemy import select

from scripts.backfill_ingredient_concepts import main as backfill_main
from stock_manager.api.ingredient_lexicon import get_lexicon, load, resolve
from stock_manager.api.models import Item, RecipeIngredient
from tests.test_accounts import bearer, register
from tests.test_today_recommendations import _create_item, _create_recipe


@pytest.mark.parametrize(("name", "concept", "form"), [
    ("卵", "egg", None), ("たまご", "egg", None), ("タマゴ", "egg", None),
    ("eggs", "egg", None), ("ＦＲＥＳＨ　ＥＧＧＳ【Ｌ】", "egg", None),
    ("トマト", "tomato", None), ("tomatoes", "tomato", None),
    ("西红柿", "tomato", None), ("fresh organic tomatoes", "tomato", None),
    ("牛乳", "milk", None), ("milk", "milk", None), ("纯牛奶", "milk", None),
    ("国産豚バラ", "pork", "belly"), ("pork belly", "pork", "belly"), ("五花肉", "pork", "belly"),
])
def test_resolve_across_locales(name, concept, form):
    assert resolve(name) == (concept, form)


@pytest.mark.parametrize(("left", "right"), [
    ("人参", "胡萝卜"), ("鸡蛋面", "鸡蛋"), ("蛋壳", "鸡蛋"),
    ("番茄膏", "番茄"), ("牛肉高汤", "牛肉"), ("花生油", "花生"),
    ("椰奶", "牛乳"), ("糯米粉", "糯米"), ("米粉", "rice flour"),
])
def test_distinct_ingredients(left, right):
    a, b = resolve(left), resolve(right)
    assert b is not None
    assert a is None or a.concept_id != b.concept_id


def test_reviewed_howtocook_alias_rules():
    path = Path(__file__).resolve().parents[1] / "scripts/howtocook_aliases.json"
    rules = json.loads(path.read_text(encoding="utf-8"))
    lexicon = get_lexicon()

    def compare(pairs, *, same, recipe_path=None):
        for left, right in pairs:
            a = lexicon.resolve(left, recipe_path=recipe_path)
            b = lexicon.resolve(right, recipe_path=recipe_path)
            assert a is not None and b is not None, (left, right, recipe_path)
            assert (a.concept_id == b.concept_id) is same, (left, right, recipe_path)

    compare(rules["same"], same=True)
    compare(rules["different"], same=False)
    for recipe_path, group in rules["recipes"].items():
        compare(group.get("same", []), same=True, recipe_path=recipe_path)
        compare(group.get("different", []), same=False, recipe_path=recipe_path)


def test_lexicon_schema_validation():
    def concept(id_, label):
        return {"id": id_, "kind": "ingredient", "names": {
            locale: {"name": label, "aliases": []} for locale in ("zh-CN", "ja", "en")
        }}

    document = {"version": 1, "concepts": [concept("one", "one")], "substitutes": [], "form_fit": []}
    with pytest.raises(ValueError, match="duplicate concept id"):
        load(json.dumps({**document, "concepts": [concept("one", "one"), concept("one", "two")]}))
    document["concepts"].append(concept("two", "one"))
    with pytest.raises(ValueError, match="alias conflict"):
        load(json.dumps(document))
    document["alias_priority"] = {"one": "two"}
    assert load(json.dumps(document)).resolve("one") == ("two", None)
    del document["version"]
    with pytest.raises(ValueError, match="Field required"):
        load(json.dumps(document))


def test_lexicon_cache_and_auth(client):
    endpoint = "/api/ingredients/lexicon"
    assert client.get(endpoint, headers={"Authorization": ""}).status_code == 401
    response = client.get(endpoint, headers={"Accept-Encoding": "gzip"})
    assert response.status_code == 200
    assert response.headers["Content-Type"].startswith("application/json")
    version = response.json()["version"]
    etag = f'W/"{version}"'
    assert response.headers["ETag"] == etag
    assert response.json()["form_fit"]
    for tag in (etag, f'"older", {etag}', f'"{version}"', "*"):
        cached = client.get(endpoint, headers={"If-None-Match": tag})
        assert cached.status_code == 304
        assert cached.content == b""
        assert cached.headers["ETag"] == etag
    assert client.get(endpoint, headers={"If-None-Match": '"older"'}).status_code == 200

    auth = bearer(register(client).json()["token"])
    space, = client.get("/api/spaces", headers=auth).json()
    assert client.get(endpoint, headers={**auth, "X-Space-Id": str(space["id"])}).status_code == 200


def test_japanese_stock_matches_chinese_with_indexed_and_legacy_recipes(client, db_session):
    # Two missing non-optional ingredients rule out the short recipe fallback.
    recipe = _create_recipe(client, "Egg dish", ["鸡蛋", "番茄", "纯牛奶", "五花肉"])
    for name, slug in (("卵", "eggs"), ("トマト", "vegetables")):
        _create_item(client, db_session, name, slug)
    url = "/api/recipes/recommendations"
    japanese = client.get(url).json()["recommendations"]
    recommended, = japanese
    assert recommended["recipe_id"] == recipe["id"]
    assert recommended["matched_inventory_items"] == ["鸡蛋", "番茄"]
    assert recommended["ingredients"][3]["form_id"] == "belly"

    for item, name in zip(db_session.scalars(select(Item).order_by(Item.id)), ("鸡蛋", "西红柿"), strict=True):
        item.name = name
    for ingredient in db_session.scalars(select(RecipeIngredient)):
        ingredient.concept_id = ingredient.form_id = ingredient.lexicon_version = None
    db_session.commit()

    assert client.get(url).json()["recommendations"] == japanese
    assert client.get("/api/recipes").json()[0]["ingredients"] == recommended["ingredients"]
    assert client.get(f"/api/recipes/{recipe['id']}").json()["ingredients"] == recommended["ingredients"]


def test_backfill_dry_run_and_version_refresh(tmp_path, capsys):
    from sqlalchemy import create_engine
    from sqlalchemy.orm import Session

    from stock_manager.api.models import Base, Recipe

    url = f"sqlite:///{tmp_path / 'backfill.db'}"
    engine = create_engine(url)
    Base.metadata.create_all(engine)
    with Session(engine, info={"space_bypass": True}) as db:
        recipe = Recipe(title="Fixture", source_type="howtocook", source_name="Fixture")
        db.add(recipe)
        db.flush()
        db.add_all([
            RecipeIngredient(recipe_id=recipe.id, ingredient_name="卵"),
            RecipeIngredient(recipe_id=recipe.id, ingredient_name="pork belly", concept_id="old", lexicon_version=1),
            RecipeIngredient(recipe_id=recipe.id, ingredient_name="unknown fixture"),
        ])
        db.commit()

        backfill_main(["--db-url", url, "--dry-run"])
        assert capsys.readouterr().out.splitlines() == [
            "Rows: 3; matched: 2; unmatched: 1", "1\tunknown fixture",
        ]
        query = select(RecipeIngredient).order_by(RecipeIngredient.id)
        assert [row.concept_id for row in db.scalars(query)] == [None, "old", None]
        backfill_main(["--db-url", url])
        db.expire_all()
        assert [(row.concept_id, row.form_id) for row in db.scalars(query)] == [
            ("egg", None), ("pork", "belly"), (None, None),
        ]
        assert {row.lexicon_version for row in db.scalars(query)} == {get_lexicon().version}
        capsys.readouterr()
        backfill_main(["--db-url", url, "--dry-run"])
        assert "Rows: 1; matched: 0; unmatched: 1" in capsys.readouterr().out
    engine.dispose()

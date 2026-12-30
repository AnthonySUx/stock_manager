import json
from pathlib import Path

import pytest
from sqlalchemy import select

from scripts.backfill_ingredient_concepts import main as backfill_main
from stock_manager.api.ingredient_lexicon import Match, get_lexicon, load, resolve
from stock_manager.api.models import Item, RecipeIngredient
from tests.account_fixture import bearer, sign_in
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
            if same:
                assert a.concept_id == b.concept_id, (left, right, recipe_path)
            else:
                # Forms of one concept (大葱 and 小葱) are still separate recipe rows.
                assert (a.concept_id, a.form_id) != (b.concept_id, b.form_id), (left, right, recipe_path)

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


def test_lexicon_cache_and_auth(client, fake_account_service):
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

    auth = bearer(sign_in(client).json()["token"])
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


# English and Japanese never use substring matching: each of these used to
# resolve to the ingredient hidden inside the name (juice -> ice, crumbs -> rum).
@pytest.mark.parametrize(("name", "expected"), [
    ("juice", "juice"), ("lemon juice", "lemon_juice"), ("apple juice", "apple_juice"),
    ("crumbs", None), ("rump steak", None), ("sweet potato", "sweet_potato"),
    ("watermelon", "watermelon"), ("licorice", None), ("salted egg", None), ("saltines", None),
    ("ice cream", "ice_cream"), ("sugar snap peas", "sugar_snap_peas"), ("corn syrup", "corn_syrup"),
    ("popcorn", None), ("almond milk", "almond_milk"), ("ginger ale", None), ("allspice", None),
    ("graham crackers", None), ("shampoo", None), ("meatballs", None), ("chicken nuggets", None),
    ("beef jerky", None), ("potato chips", None), ("rice paper", None), ("fish balls", None),
    ("cottage cheese", None), ("half and half", None), ("eggplant", "eggplant"),
    ("egg noodles", "egg_noodles"), ("pineapple", "pineapple"), ("grapefruit", "grapefruit"),
    ("teabag", None),
    ("green tea", "green_tea"), ("coconut oil", "coconut_oil"), ("red wine", "red_wine"),
    ("steak", "beef_steak"), ("peppercorns", "pepper"),
    # Listed modifiers are dropped only before a second exact lookup.
    ("hard boiled eggs", "egg"), ("boiled egg", "egg"), ("large eggs", "egg"),
    ("unsalted butter", "butter"), ("chopped onion", "onion"),
    ("boneless skinless chicken breast", "chicken_breast"), ("canned corn", "corn"),
    # Japanese
    ("アイスクリーム", "ice_cream"), ("トマトソース", None), ("スイートポテト", None),
    ("玉子焼き", None), ("卵焼き", None), ("ゆで卵", "egg"), ("おろし生姜", "ginger"),
    ("チューブにんにく", "garlic"), ("減塩醤油", "soy_sauce"), ("無塩バター", "butter"),
    ("たけのこ水煮", "bamboo_shoot"), ("さば缶", "mackerel"), ("りんごジュース", "apple_juice"),
    ("豚バラスライス", "pork"), ("豚肉切り落とし", "pork"), ("冷凍うどん", "udon"),
])
def test_english_and_japanese_do_not_match_substrings(name, expected):
    match = resolve(name, locale="ja" if not name.isascii() else "en")
    assert (match.concept_id if match else None) == expected


@pytest.mark.parametrize(("name", "expected"), [
    # Chinese keeps substring matching, but not when a product suffix follows.
    ("苹果汁", "apple_juice"), ("杏仁奶", "almond_milk"), ("玉米糖浆", "corn_syrup"),
    ("葡萄酒", "wine"), ("柚子醋", "ponzu"), ("海带芽", "wakame"), ("牛肉高汤", "beef_stock"),
    ("鸡胸肉丁", "chicken_breast"), ("土鸡蛋", "egg"), ("嫩豆腐", "tofu"),
    ("牛肉丸", None), ("豆腐干", None), ("饺子皮", None), ("橙皮", None),
])
def test_chinese_substrings_skip_derived_products(name, expected):
    match = resolve(name)
    assert (match.concept_id if match else None) == expected


@pytest.mark.parametrize(("name", "chinese", "japanese"), [
    ("人参", "ginseng", "carrot"),
    ("酒", "liquor", "sake"),
    ("米粉", "rice_noodle", "rice_flour"),
    ("柚子", "pomelo", "yuzu"),
])
def test_kanji_meaning_depends_on_language(name, chinese, japanese):
    assert resolve(name).concept_id == chinese
    assert resolve(name, locale="zh-CN").concept_id == chinese
    assert resolve(name, locale="ja").concept_id == japanese
    assert get_lexicon().ambiguous[name] == {"zh-CN": chinese, "ja": japanese}


@pytest.mark.parametrize(("name", "concept", "form"), [
    ("豚こま", "pork", "slice"), ("牛こま", "beef", "slice"), ("合いびき肉", "mixed_ground_meat", None),
    ("牛すじ", "beef_tendon", None), ("さば", "mackerel", None), ("しらす", "whitebait", None),
    ("えのき", "enoki", None), ("まいたけ", "maitake", None), ("エリンギ", "king_oyster_mushroom", None),
    ("ウインナー", "sausage", None), ("白飯", "rice", "cooked"), ("甜面醤", "sweet_bean_sauce", None),
    ("鶏ガラスープの素", "chicken_powder", None), ("天ぷら粉", "tempura_flour", None),
    ("明太子", "mentaiko", None), ("たらこ", "cod_roe", None), ("ぶり", "yellowtail", None),
    ("あじ", "horse_mackerel", None), ("いわし", "sardine", None), ("ささみ", "chicken_tender", None),
    ("大葉", "shiso", None), ("みょうが", "myoga", None), ("はんぺん", "hanpen", None),
    ("めんつゆ", "mentsuyu", None), ("中濃ソース", "tonkatsu_sauce", None), ("中華麺", "noodle", None),
    ("コンソメ", "stock_cube", None), ("カレールー", "curry_roux", None), ("菜の花", "nanohana", None),
])
def test_japanese_household_staples(name, concept, form):
    assert resolve(name, locale="ja") == (concept, form)


def test_lexicon_rejects_conflicts_within_one_language_only():
    def concept(id_, zh, ja):
        return {"id": id_, "kind": "ingredient", "names": {
            "zh-CN": {"name": zh, "aliases": []}, "ja": {"name": ja, "aliases": []},
            "en": {"name": id_, "aliases": []},
        }}

    document = {"version": 1, "substitutes": [], "form_fit": []}
    lexicon = load(json.dumps({**document, "concepts": [concept("ginseng", "人参", "高麗人参"), concept("carrot", "胡萝卜", "人参")]}))
    assert lexicon.resolve("人参").concept_id == "ginseng"
    assert lexicon.resolve("人参", locale="ja").concept_id == "carrot"
    with pytest.raises(ValueError, match="alias conflict"):
        load(json.dumps({**document, "concepts": [concept("one", "同", "a"), concept("two", "同", "b")]}))


def test_japanese_household_matches_carrot_recipe(client, db_session):
    recipe = _create_recipe(client, "Carrot dish", ["胡萝卜", "牛肉", "西红柿"])
    _create_item(client, db_session, "人参", "vegetables")
    url = "/api/recipes/recommendations"

    def matched():
        rows = [row for row in client.get(url).json()["recommendations"] if row["recipe_id"] == recipe["id"]]
        return rows[0]["matched_inventory_items"] if rows else []

    # Without a household language, 人参 is read as Chinese (ginseng).
    assert "胡萝卜" not in matched()
    assert client.patch("/api/settings", json={"default_locale": "ja"}).status_code == 200
    assert matched() == ["胡萝卜"]


def test_latin_spellings_live_under_english():
    # Latin-script names only reach the English index, so they must be filed there.
    for concept in get_lexicon().document.concepts:
        for locale in ("zh-CN", "ja"):
            names = concept.names[locale]
            assert not [name for name in [names.name, *names.aliases] if name.isascii()], concept.id
    assert resolve("paprika").concept_id == "paprika_powder"


def test_substitute_forms_validate_and_take_precedence():
    document = get_lexicon().document.model_dump(mode="json")
    note = {"zh-CN": "可用", "ja": "使用可", "en": "Works"}
    generic = {"want": "pork", "have": "ground_pork", "fit": "good", "note": note}
    want_only = {**generic, "want_form": "slice", "fit": "ok"}
    have_only = {**generic, "have_form": "mince", "fit": "exact"}
    both = {**want_only, "have_form": "mince", "fit": "poor"}

    for rules in ([generic, want_only, have_only, both], [both, have_only, want_only, generic]):
        lexicon = load(json.dumps({**document, "substitutes": rules}))
        pork = Match("pork", "slice")
        mince = Match("ground_pork", "mince")
        assert lexicon.substitute(pork, mince).fit == "poor"
        assert lexicon.substitute(pork, Match("ground_pork")).fit == "ok"
        assert lexicon.substitute(Match("pork"), mince).fit == "exact"
        assert lexicon.substitute(Match("pork"), Match("ground_pork")).fit == "good"

    lexicon = load(json.dumps({**document, "substitutes": [generic, have_only, want_only]}))
    assert lexicon.substitute(Match("pork", "slice"), Match("ground_pork", "mince")).fit == "ok"

    for invalid in ({"want_form": "missing"}, {"have_form": "slice"}):
        with pytest.raises(ValueError, match="unknown substitute form"):
            load(json.dumps({**document, "substitutes": [{**generic, **invalid}]}))

    invalid_form_fit = {**document["form_fit"][0], "have_form": "mince"}
    with pytest.raises(ValueError, match="Extra inputs are not permitted"):
        load(json.dumps({**document, "form_fit": [invalid_form_fit]}))

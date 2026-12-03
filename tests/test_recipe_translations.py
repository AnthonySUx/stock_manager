"""Recipe localization preserves source data and stock identity."""
from io import BytesIO
import json
from zipfile import ZipFile

import pytest
from sqlalchemy import select, update

from scripts.sync_recipe_translations import sync
from scripts.translate_howtocook import UNIT_FILE
from scripts.translate_howtocook import main as translate
from stock_manager.api.ingredient_lexicon import ingredient_fields
from stock_manager.api.models import Recipe, RecipeIngredient, RecipeStep, RecipeTranslation, RestockItem
from stock_manager.api.recipe_translations import ROOT, TranslationFile, load_file
from tests.test_explore import _create_item

SOURCE = "dishes/vegetable_dish/番茄炒蛋.md"
SHA = "a" * 64
ZH = {"Accept-Language": "zh-CN"}
JA = {"Accept-Language": "ja-JP"}
EN = {"Accept-Language": "en-US"}


def seed_recipe(db):
    recipe = Recipe(
        source_type="howtocook", title="番茄炒蛋", source_path=SOURCE, source_sha256=SHA, raw_markdown="# 番茄炒蛋",
        ingredients=[
            RecipeIngredient(ingredient_name=name, quantity="2", unit="个", sort_order=sort_order,
                             **ingredient_fields(name))
            for name, sort_order in (("鸡蛋", 20), ("番茄", 10))
        ],
        steps=[RecipeStep(step_number=1, instruction="切成2块。")],
    )
    db.add(recipe)
    db.commit()
    return recipe.id


def sample(locale):
    ja = locale == "ja"
    return TranslationFile(
        source_path=SOURCE, source_sha256=SHA, locale=locale, translator="human" if ja else "ai:fixture",
        reviewed=ja, lexicon_version=1, title="トマトと卵の炒め物" if ja else "Tomato and egg stir-fry",
        steps=["2切れに切る。"] if ja else ["Cut into 2 pieces."],
        ingredients=[
            {"source_name": original, "name": japanese if ja else english, "quantity": "2", "unit": "個" if ja else ""}
            for original, japanese, english in (("番茄", "トマト", "Tomato"), ("鸡蛋", "卵", "Egg"))
        ],
    )


def write_document(root, document):
    path = root / document.relative_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(document.model_dump_json(), encoding="utf-8")
    return path


@pytest.fixture
def translated_recipe(db_session, tmp_path):
    recipe_id = seed_recipe(db_session)
    for lang in ("ja", "en"):
        write_document(tmp_path, sample(lang))
    assert sync(db_session, tmp_path)["written"] == 2
    return recipe_id


def test_schema_and_handwritten_examples(tmp_path):
    path = write_document(tmp_path, sample("ja"))
    raw = json.loads(path.read_text())
    del raw["ingredients"][0]["quantity"]
    path.write_text(json.dumps(raw))
    with pytest.raises(ValueError, match=r"番茄炒蛋.json: ingredients.0.quantity"):
        load_file(path)
    samples = [load_file(path) for path in ROOT.rglob("*.json")]
    assert {doc.locale for doc in samples} == {"ja", "en"}
    # The handwritten examples stay human; generated files are machine output awaiting review.
    assert {doc.source_path for doc in samples if doc.translator == "human"} == {"dishes/vegetable_dish/皮蛋豆腐.md"}
    assert all(doc.translator.startswith("ai:") and not doc.reviewed for doc in samples if doc.translator != "human")


@pytest.mark.parametrize("field", ["steps", "ingredients"])
def test_sync_rejects_wrong_counts(db_session, tmp_path, field):
    seed_recipe(db_session)
    write_document(tmp_path, sample("ja").model_copy(update={field: []}))
    with pytest.raises(ValueError, match=rf"番茄炒蛋.json: {field}: count"):
        sync(db_session, tmp_path)
    assert db_session.scalars(select(RecipeTranslation)).all() == []


def test_sync_dry_run_is_idempotent_and_keeps_stale_rows(db_session, tmp_path):
    recipe_id = seed_recipe(db_session)
    write_document(tmp_path, sample("ja"))
    write_document(tmp_path, sample("en").model_copy(update={"source_path": "dishes/vegetable_dish/missing.md"}))
    assert sync(db_session, tmp_path, dry_run=True) == {
        "files": 2, "written": 1, "stale": 0, "missing": 1, "unchanged": 0,
    }
    assert not db_session.scalars(select(RecipeTranslation)).all()
    assert sync(db_session, tmp_path)["written"] == 1
    assert sync(db_session, tmp_path)["unchanged"] == 1
    updated = sample("ja").model_copy(update={"reviewed": False})
    write_document(tmp_path, updated)
    assert sync(db_session, tmp_path)["written"] == 1
    db_session.execute(update(Recipe.__table__).where(Recipe.id == recipe_id).values(source_sha256="b" * 64))
    db_session.commit()
    assert sync(db_session, tmp_path)["stale"] == 1
    assert db_session.get(RecipeTranslation, (recipe_id, "ja")).source_sha256 == SHA


def test_display_choice_metadata_search_and_stale_fallback(client, db_session, translated_recipe):
    path = f"/api/recipes/{translated_recipe}"
    original = client.get(path).json()
    assert original == client.get(path, headers=ZH).json()
    assert original["title"] == "番茄炒蛋" and "translation" not in original
    assert "source_name" not in original["ingredients"][0]
    response = client.get(path, headers=JA)
    assert "Accept-Language" in response.headers["vary"].split(", ")
    japanese = response.json()
    assert japanese["title"] == sample("ja").title and japanese["title_original"] == original["title"]
    assert japanese["translation"] == {"locale": "ja", "machine": False, "reviewed": True}
    assert japanese["steps"][0]["instruction"] == "2切れに切る。"
    assert japanese["ingredients"][0]["ingredient_name"] == "トマト"
    assert japanese["ingredients"][0]["source_name"] == "番茄"
    assert japanese["ingredients"][0]["concept_id"] == original["ingredients"][0]["concept_id"]
    english = client.get(path, headers=JA, params={"locale": "en"}).json()
    assert english["translation"] == {"locale": "en", "machine": True, "reviewed": False}
    assert english["ingredients"][0]["unit"] == ""
    result = client.get("/api/recipes", headers=EN, params={"query": "tomato AND egg"})
    assert "Accept-Language" in result.headers["vary"].split(", ")
    assert [row["id"] for row in result.json()] == [translated_recipe]
    assert client.get("/api/recipes", headers=ZH, params={"query": english["title"]}).json() == []
    assert client.patch("/api/settings", json={"default_locale": "ja"}).is_success
    assert client.get(path).json()["title"] == sample("ja").title
    assert client.get(path, headers=EN).json()["title"] == sample("en").title
    assert client.get(path, headers=ZH).json() == original
    db_session.delete(db_session.get(RecipeTranslation, (translated_recipe, "en")))
    db_session.commit()
    assert client.get(path, headers=EN).json() == {**original, "translation": None}
    db_session.execute(update(Recipe.__table__).where(Recipe.id == translated_recipe).values(source_sha256="b" * 64))
    db_session.commit()
    stale = client.get(path, headers=JA).json()
    assert stale == {**client.get(path, headers=ZH).json(), "translation": None}
    assert client.get("/api/recipes", headers=JA, params={"query": japanese["title"]}).json() == []


def test_localized_reads_and_restock_do_not_change_match_or_stock_units(client, db_session, translated_recipe):
    path = f"/api/recipes/{translated_recipe}"
    _create_item(client, db_session, "Egg", "eggs", quantity_value=4, quantity_unit="个")
    recommendation = client.get("/api/recipes/recommendations", headers=JA)
    assert "Accept-Language" in recommendation.headers["vary"].split(", ")
    row = next(row for row in recommendation.json()["recommendations"] if row["recipe_id"] == translated_recipe)
    assert row["title"] == sample("ja").title and row["missing_ingredients"] == ["トマト"]
    assert row["matched_inventory_items"] == ["鸡蛋"]
    assert row["ingredients"][1]["ingredient_name"] == "卵"
    result = client.get(path + "/consume-preview", headers=EN)
    assert "Accept-Language" in result.headers["vary"].split(", ")
    preview = result.json()
    assert preview["title"] == sample("en").title and preview["unmatched_ingredients"] == ["Tomato"]
    suggestion, = preview["suggestions"]
    assert suggestion["ingredient_name"] == "Egg" and suggestion["item_name"] == "Egg"
    assert suggestion["recipe_quantity"] == "2" and suggestion["unit"] == "个"
    response = client.post("/api/recipes/cook-preview", headers=EN, json={"recipe_ids": [translated_recipe]})
    assert "Accept-Language" in response.headers["vary"].split(", ")
    assert response.json()["recipes"] == [preview]
    assert response.json()["shortages"][0]["name"] == "Tomato"
    added = client.post(path + "/missing-to-restock", headers=JA, json={})
    assert "Accept-Language" in added.headers["vary"].split(", ")
    assert added.json()["created"][0]["name"] == "トマト"
    stored = db_session.scalar(select(RestockItem))
    assert stored.concept_id == ingredient_fields("番茄")["concept_id"]
    assert client.post(path + "/missing-to-restock", headers=EN, json={}).json()["created"] == []


@pytest.mark.parametrize("stream", [False, True])
def test_explore_links_translated_name(client, fake_ai, translated_recipe, stream):
    title = sample("en").title
    fake_ai.reply = json.dumps({"ideas": [{"title": title, "matched_ingredients": []}]})
    path = "/api/recipes/explore" + ("/stream" if stream else "")
    response = client.post(path, headers=EN, json={"mode": "natural_language", "natural_language": "Dinner"})
    assert "Accept-Language" in response.headers["vary"].split(", ")
    if stream:
        events = [json.loads(line[6:]) for line in response.text.splitlines() if line.startswith("data: ")]
        idea, = [event for event in events if "idea_id" in event]
    else:
        idea, = response.json()["ideas"]
    assert (idea["recipe_id"], idea["title_original"], idea["title"]) == (translated_recipe, "番茄炒蛋", title)
    assert idea["translation"]["locale"] == "en"


def test_fork_persists_translated_content_and_export_does_not_negotiate(client, db_session, translated_recipe):
    path = f"/api/recipes/{translated_recipe}"
    chinese = client.post(path + "/fork", headers=ZH).json()
    japanese = client.post(path + "/fork", headers=JA).json()
    assert japanese["title"] == sample("ja").title
    assert japanese["steps"][0]["instruction"] == sample("ja").steps[0]
    assert japanese["raw_markdown"] == chinese["raw_markdown"] == "# 番茄炒蛋"
    original_rows = db_session.get(Recipe, translated_recipe).ingredients
    copied_rows = db_session.get(Recipe, japanese["id"]).ingredients
    assert {row.sort_order: (row.concept_id, row.form_id) for row in copied_rows} == {
        row.sort_order: (row.concept_id, row.form_id) for row in original_rows
    }
    export = client.get("/api/recipes/export", params={"ids": chinese["id"]}, headers=EN)
    with ZipFile(BytesIO(export.content)) as archive:
        original, = json.loads(archive.read("recipes.json"))["recipes"]
        assert original["title"] == "番茄炒蛋"
        assert original["steps"][0]["instruction"] == "切成2块。"


def test_translation_script_dry_run_fake_retry_cache_and_human(tmp_path, capsys, fake_ai):
    source = tmp_path / "source" / SOURCE
    source.parent.mkdir(parents=True)
    source.write_text(
        "# 番茄炒蛋的做法\n\n## 必备原料和工具\n\n- 番茄 1斤\n- 玄露 1毫升\n- 豆腐 1盒\n\n"
        "## 操作步骤\n\n1. 炒2分钟。\n", encoding="utf-8",
    )
    out = tmp_path / "out"
    args = ["--source", str(tmp_path / "source"), "--locale", "en", "--only", SOURCE, "--out", str(out)]
    assert translate(args + ["--dry-run"]) == 0
    assert "recipes=1 jobs=1" in capsys.readouterr().out and not fake_ai.requests and not out.exists()
    names = {"0": "Tomatoes", "1": "Sauce", "2": "Tofu"}
    valid = json.dumps({"title": "Tomato stir-fry", "steps": ["Fry for 2 minutes."], "names": names})
    invalid = json.dumps({"title": "Tomato stir-fry", "steps": ["Fry for 20 minutes."], "names": names})
    fake_ai.responses = [invalid, valid]
    assert translate(args) == 0
    assert len(fake_ai.requests) == 2
    payload = json.loads(fake_ai.prompts[0])
    assert payload["glossary"]["0"].lower() == "tomato"
    # The glossary is a base term only; every name goes to the model so qualifiers survive.
    assert "1" not in payload["glossary"]
    assert payload["names_to_translate"] == {"0": "番茄", "1": "玄露", "2": "豆腐"}
    assert payload["ingredients"]["2"] == {"name": "豆腐", "quantity": "1", "unit": "box"}
    path, = out.rglob("*.json")
    generated = load_file(path)
    assert (generated.ingredients[0].quantity, generated.ingredients[0].unit) == ("500", "g")
    assert generated.ingredients[2].unit == "box"
    assert [row.name for row in generated.ingredients] == ["Tomatoes", "Sauce", "Tofu"]
    assert translate(args) == 0 and len(fake_ai.requests) == 2
    fake_ai.responses = [invalid, invalid]
    assert translate(args + ["--force"]) == 1
    assert "missing source numbers" in capsys.readouterr().out
    assert load_file(path) == generated
    path.write_text(generated.model_copy(update={"translator": "human", "reviewed": True}).model_dump_json())
    assert translate(args + ["--force"]) == 0 and len(fake_ai.requests) == 4
    assert load_file(path).translator == "human"


def test_english_units_are_singular_and_tofu_samples_use_the_unit_table():
    units = json.loads(UNIT_FILE.read_text(encoding="utf-8"))["units"]
    assert not {entry["en"] for entry in units.values() if entry["en"].endswith("s")}
    assert (units["盒"]["en"], units["盒"]["ja"]) == ("box", "パック")
    for locale in ("en", "ja"):
        sample_path = ROOT / locale / "dishes/vegetable_dish/皮蛋豆腐.json"
        tofu, = [row for row in load_file(sample_path).ingredients if row.source_name == "内酯豆腐"]
        assert tofu.unit == units["盒"][locale]

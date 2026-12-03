"""Issue #48: fewer queries and no writes on reads, with identical results."""

from contextlib import contextmanager
from datetime import date, timedelta

import pytest
from sqlalchemy import event, func

from stock_manager.api import media
from stock_manager.api.category_services import get_category_by_slug
from stock_manager.api.models import (
    Category,
    Item,
    Recipe,
    RecipeFavorite,
    RecipeIngredient,
    RecipeUsageHistory,
    RestockItem,
)
from stock_manager.api.recipe_schemas import RecipeRecommendation
from stock_manager.api.recipe_services import get_recipes
from stock_manager.api.text_search import contains_ci
from tests.conftest import test_engine
from tests.helpers import make_item_create_payload, make_item_model_data
from tests.recommendations_reference import get_recommendations as reference_recommendations


@contextmanager
def count_sql():
    """Collect the SQL statements run inside the block."""
    statements: list[str] = []

    def before(conn, cursor, statement, *args):
        statements.append(" ".join(statement.split()).lower())

    event.listen(test_engine, "before_cursor_execute", before)
    try:
        yield statements
    finally:
        event.remove(test_engine, "before_cursor_execute", before)


def _selects_from(statements, table):
    return [s for s in statements if s.startswith("select") and f"from {table}" in s]


def _item(client, db_session, name, expires_in_days, quantity=2):
    today = date.today()
    expiration = today + timedelta(days=expires_in_days)
    when = expiration.isoformat()
    payload = make_item_create_payload(
        name=name,
        category_id=get_category_by_slug(db_session, "vegetables").id,
        quantity_value=quantity,
        purchase_date=min(today, expiration).isoformat(),
        unopened_expiration_date=when,
        current_expiration_date=when,
    )
    response = client.post("/api/items", json=payload)
    assert response.status_code == 201, response.text
    return response.json()["id"]


# ─── Items: status refresh and reminders ──────────────────────────


class TestReminders:
    def test_order_and_content(self, client, db_session):
        expired_a = _item(client, db_session, "过期A", -3)
        soon_a = _item(client, db_session, "临期A", 1)
        _item(client, db_session, "正常", 30)
        expired_b = _item(client, db_session, "过期B", -1)
        soon_b = _item(client, db_session, "临期B", 0)
        used = _item(client, db_session, "用完", -5)
        assert client.post(f"/api/items/{used}/consume", json={"quantity": 2}).status_code == 200

        response = client.get("/api/items/reminders")

        assert response.status_code == 200
        # Expiring soon first, then expired; each in id order (same as before #48).
        assert [i["id"] for i in response.json()] == [soon_a, soon_b, expired_a, expired_b]

    def test_reminders_refresh_in_bulk_and_select_once(self, client, db_session):
        _item(client, db_session, "临期", 1)
        _item(client, db_session, "过期", -1)

        with count_sql() as statements:
            assert client.get("/api/items/reminders").status_code == 200

        item_selects = _selects_from(statements, "items")
        assert len(item_selects) == 1
        assert "where items.status in" in item_selects[0]
        assert 1 <= sum(s.startswith("update items ") for s in statements) <= 4

    def test_reminders_see_status_that_went_stale(self, client, db_session):
        item_id = _item(client, db_session, "牛奶", 30)
        # Simulate time passing: the stored status is now out of date.
        item = db_session.get(Item, item_id)
        item.current_expiration_date = (date.today() - timedelta(days=1)).isoformat()
        db_session.commit()

        assert [i["id"] for i in client.get("/api/items/reminders").json()] == [item_id]


class TestRefreshWritesOnlyWhenNeeded:
    def _count_commits(self, db_session, monkeypatch):
        calls = []
        real = db_session.commit
        monkeypatch.setattr(db_session, "commit", lambda: (calls.append(1), real())[1])
        return calls

    def test_read_without_changes_does_not_commit(self, client, db_session, monkeypatch):
        _item(client, db_session, "番茄", 30)
        commits = self._count_commits(db_session, monkeypatch)

        for url in ("/api/items", "/api/items/search?keyword=番", "/api/items/reminders"):
            assert client.get(url).status_code == 200

        assert commits == []

    def test_stale_status_is_fixed_and_committed(self, client, db_session, monkeypatch):
        item_id = _item(client, db_session, "番茄", 30)
        item = db_session.get(Item, item_id)
        item.current_expiration_date = (date.today() + timedelta(days=1)).isoformat()
        db_session.commit()
        commits = self._count_commits(db_session, monkeypatch)

        listed = client.get("/api/items").json()

        assert [i["status"] for i in listed] == ["expiring soon"]
        assert commits == [1]


def _distinct_category_ids(db, count):
    categories = [Category(name=f"Category {i}", slug=f"category-{i}") for i in range(count)]
    db.add_all(categories)
    db.flush()
    return [category.id for category in categories]


def test_item_list_query_count_does_not_grow_with_item_count(client, db_session):
    category_ids = _distinct_category_ids(db_session, 22)
    counts = []
    for added, total in ((2, 2), (20, 22)):
        db_session.add_all(
            Item(**make_item_model_data(
                category_id=category_ids[index],
                current_expiration_date="infinite",
                status="expired",
            ))
            for index in range(total - added, total)
        )
        db_session.commit()

        with count_sql() as statements:
            response = client.get("/api/items?status=active")

        assert response.status_code == 200
        assert len(response.json()) == total
        assert len(_selects_from(statements, "items")) == 1
        counts.append(len(statements))

    assert counts[0] == counts[1]


def test_restock_list_query_count_does_not_grow_with_distinct_categories(client, db_session):
    category_ids = _distinct_category_ids(db_session, 20)
    counts = []
    for start, end in ((0, 2), (2, 20)):
        db_session.add_all(
            RestockItem(name=f"Stock {i}", category_id=category_ids[i])
            for i in range(start, end)
        )
        db_session.commit()
        with count_sql() as statements:
            response = client.get("/api/restock")

        assert response.status_code == 200
        assert len({item["category"]["id"] for item in response.json()}) == end
        assert len(_selects_from(statements, "categories")) == 1
        counts.append(len(statements))

    assert counts[0] == counts[1]


# ─── Recipes list: same order as the old in-memory version ────────


def _old_get_recipes(db, *, source_type=None, category=None, query=None,
                     favorite_only=False, limit=20, offset=0):
    """get_recipes as it was before #48 (load all, sort in Python, slice)."""
    q = db.query(Recipe)
    if source_type:
        q = q.filter(Recipe.source_type == source_type)
    if category:
        q = q.filter(func.lower(Recipe.category) == category.lower())
    if query:
        # Since #49 the filter matches literally (no LIKE wildcards).
        q = q.filter(
            contains_ci(Recipe.title, query)
            | contains_ci(func.coalesce(Recipe.description, ""), query)
        )
    if favorite_only:
        q = q.filter(Recipe.id.in_(db.query(RecipeFavorite.recipe_id)))
    results = q.order_by(Recipe.id).all()
    fav_ids = {r[0] for r in db.query(RecipeFavorite.recipe_id).all()}
    cooked_ids = {r[0] for r in db.query(RecipeUsageHistory.recipe_id).filter(
        RecipeUsageHistory.event_type == "cooked").all()}
    if not query:
        results.sort(key=lambda r: (
            r.id not in fav_ids, r.id not in (fav_ids | cooked_ids), not r.is_user_created, r.id,
        ))
    else:
        q_lower = query.lower().strip()

        def search_score(recipe):
            score = 0
            title_lower = recipe.title.lower()
            if recipe.is_user_created:
                score += 100
            if recipe.id in fav_ids:
                score += 80
            if recipe.id in cooked_ids:
                score += 60
            if title_lower == q_lower:
                score += 50
            elif q_lower in title_lower:
                score += 40
            for ing in recipe.ingredients or []:
                if q_lower in ing.ingredient_name.lower() or (
                    ing.normalized_name and q_lower in ing.normalized_name.lower()
                ):
                    score += 25
                    break
            if recipe.description and q_lower in recipe.description.lower():
                score += 10
            return score

        results.sort(key=search_score, reverse=True)
    return results[offset:offset + limit]


TITLES = ["番茄炒蛋", "番茄", "番茄牛腩", "土豆丝", "红烧肉", "Tomato Soup", "tomato", "蛋炒饭",
          "凉拌黄瓜", "番茄鸡蛋面", "鸡蛋羹", "50%糖奶茶", "a_b 饼"]


@pytest.fixture()
def recipe_library(db_session):
    """Recipes covering every scoring rule, with ties on purpose."""
    for i, title in enumerate(TITLES * 2):
        recipe = Recipe(
            title=title,
            source_type="user" if i % 3 == 1 else "howtocook",
            is_user_created=(i % 3 == 1),
            category=["meat_dish", "vegetable_dish", "soup"][i % 4 % 3],
            description=[None, "", "家常 番茄 味道", "TOMATO rich", "含 50% 糖"][i % 5],
        )
        db_session.add(recipe)
        db_session.flush()
        names = [("番茄", None), ("鸡蛋", "蛋"), ("盐", None)][: i % 4]
        if i % 6 == 5:
            # Matches "番茄" only through its normalized name.
            names = [("西红柿", "番茄")]
        for j, (name, norm) in enumerate(names):
            db_session.add(RecipeIngredient(recipe_id=recipe.id, ingredient_name=name,
                                            normalized_name=norm, sort_order=j))
        if i % 4 == 0:
            db_session.add(RecipeFavorite(recipe_id=recipe.id))
        if i % 5 in (0, 2):
            db_session.add(RecipeUsageHistory(recipe_id=recipe.id, event_type="cooked"))
            db_session.add(RecipeUsageHistory(recipe_id=recipe.id, event_type="cooked"))
        if i % 7 == 0:
            db_session.add(RecipeUsageHistory(recipe_id=recipe.id, event_type="recommended"))
    # Matched by the "  " query through the title; descriptions missing, empty, set.
    for description in (None, "", "家常"):
        db_session.add(Recipe(title="家常  小炒", source_type="howtocook", description=description))
    db_session.commit()


# "  " is empty after strip(): every substring test is true, except that an
# empty or missing description must still score 0.
QUERIES = [None, "番茄", "番茄炒蛋", "tomato", "TOMATO", "蛋", "鸡蛋", "50%", "_", "a_b", " 番茄 ",
           "  ", "不存在"]
FILTERS = [
    {},
    {"favorite_only": True},
    {"source_type": "user"},
    {"category": "SOUP"},
    {"source_type": "howtocook", "favorite_only": True},
]
PAGES = [(20, 0), (5, 0), (5, 5), (7, 3), (100, 0), (3, 40)]


@pytest.mark.parametrize("query", QUERIES)
@pytest.mark.parametrize("filters", FILTERS)
def test_get_recipes_order_matches_old_version(db_session, recipe_library, query, filters):
    for limit, offset in PAGES:
        kwargs = dict(filters, query=query, limit=limit, offset=offset)
        expected = [r.id for r in _old_get_recipes(db_session, **kwargs)]
        assert [r.id for r in get_recipes(db_session, **kwargs)] == expected, kwargs


def test_recipe_list_queries_do_not_grow_with_page_size(
    client, db_session, recipe_library, tmp_path, monkeypatch,
):
    assert client.patch("/api/settings", json={"kitchen_equipment": ["oven"]}).status_code == 200
    recipes = [Recipe(title=f"Extra recipe {index}", source_type="howtocook") for index in range(100)]
    db_session.add_all(recipes)
    db_session.flush()
    db_session.add_all(RecipeIngredient(recipe_id=recipe.id, ingredient_name="Tomato") for recipe in recipes)
    db_session.commit()

    counts = []
    for limit in (2, 100):
        monkeypatch.delenv("MEDIA_DIR", raising=False)
        media.reload_config()
        with count_sql() as baseline:
            assert client.get(f"/api/recipes?limit={limit}").status_code == 200
        monkeypatch.setenv("MEDIA_DIR", str(tmp_path))
        media.reload_config()
        with count_sql() as statements:
            response = client.get(f"/api/recipes?limit={limit}")
        assert len(response.json()) == limit
        assert len(_selects_from(statements, "recipe_ingredients")) == 1
        assert len(_selects_from(statements, "recipe_photos")) == 1
        assert len(_selects_from(statements, "recipe_equipment")) == 1
        assert sum("join household_equipment" in sql for sql in statements) == 1
        # Page, ingredients, two flags, recipe equipment, and household equipment.
        assert len(baseline) == 6
        assert len(statements) == len(baseline) + 1
        counts.append(len(statements))
    assert counts[0] == counts[1]


def test_recipe_list_flags_match_detail(client, db_session, recipe_library):
    for query in ("", "&query=番茄"):
        listed = client.get(f"/api/recipes?limit=100{query}").json()
        assert listed
        for summary in listed:
            detail = client.get(f"/api/recipes/{summary['id']}").json()
            assert summary["ingredients"] == detail["ingredients"]
            assert summary["updated_at"] == detail["updated_at"]
            assert "steps" not in summary
            assert (summary["is_favorite"], summary["has_been_cooked"]) == (
                detail["is_favorite"], detail["has_been_cooked"]
            )


# ─── Recommendations: ingredients in one query ────────────────────


def test_recommendations_load_ingredients_once(
    client, db_session, recipe_library, tmp_path, monkeypatch,
):
    _item(client, db_session, "番茄", 1)
    from stock_manager.api.space_scope import bypass

    with bypass(db_session):
        for recipe in db_session.query(Recipe):
            recipe.source_type = "howtocook"
            recipe.space_id = None
            recipe.source_path = f"dishes/{recipe.category}/{recipe.id}.md"
        db_session.commit()

    from tests.test_recipe_photos import source_photo

    monkeypatch.setenv("MEDIA_DIR", str(tmp_path))
    media.reload_config()
    covers = {recipe.id: source_photo(db_session, recipe.id) for recipe in db_session.query(Recipe).all()}
    for limit in (1, 50):
        monkeypatch.delenv("MEDIA_DIR", raising=False)
        media.reload_config()
        with count_sql() as baseline:
            assert client.get(f"/api/recipes/recommendations?limit={limit}").status_code == 200

        monkeypatch.setenv("MEDIA_DIR", str(tmp_path))
        media.reload_config()
        with count_sql() as statements:
            response = client.get(f"/api/recipes/recommendations?limit={limit}")

        assert response.status_code == 200
        assert response.json()["recommendations"]
        for row in response.json()["recommendations"]:
            assert row["cover"]["id"] == covers[row["recipe_id"]]
        ingredient_queries = _selects_from(statements, "recipe_ingredients")
        assert len([sql for sql in ingredient_queries if not sql.startswith("select distinct")]) == 1
        assert len([sql for sql in ingredient_queries if sql.startswith("select distinct")]) == 1
        assert len(_selects_from(statements, "recipe_photos")) == 1
        assert len(statements) == len(baseline) + 1


def test_recommendations_with_no_recipes(client, db_session):
    _item(client, db_session, "番茄", 1)
    response = client.get("/api/recipes/recommendations")
    assert response.status_code == 200
    assert response.json()["recommendations"] == []


def test_flags_helper_handles_empty_page(db_session):
    from stock_manager.api.recipe_services import get_recipe_flags
    assert get_recipe_flags(db_session, []) == (set(), set())


def test_recommendations_query_budget_and_result_parity_for_1000_recipes(client, db_session):
    recipes = [
        Recipe(title=f"Recipe {index}", source_type="user", source_name="User", category="soup")
        for index in range(1000)
    ]
    db_session.add_all(recipes)
    db_session.flush()
    candidate_ids = [recipe.id for recipe in recipes[:10]]
    all_ids = [recipe.id for recipe in recipes]
    db_session.add_all(
        RecipeIngredient(recipe_id=recipe_id, ingredient_name=f"Missing {line}")
        for recipe_id in all_ids[10:]
        for line in range(2)
    )
    db_session.commit()

    expected = reference_recommendations(db_session, limit=20)
    db_session.expunge_all()
    loaded_ids = []

    def track_recipe_load(recipe, _context):
        loaded_ids.append(recipe.id)

    event.listen(Recipe, "load", track_recipe_load)
    try:
        with count_sql() as statements:
            response = client.get("/api/recipes/recommendations", params={"limit": 20})
    finally:
        event.remove(Recipe, "load", track_recipe_load)

    assert response.status_code == 200, response.text
    assert response.json()["recommendations"] == [
        RecipeRecommendation(**row).model_dump(mode="json") for row in expected
    ]
    assert [recipe["recipe_id"] for recipe in expected] == candidate_ids
    assert loaded_ids == candidate_ids
    # One extra settings read picks the household language for name matching.
    assert len(statements) <= 12


@pytest.mark.parametrize("field", ["ingredients", "steps"])
def test_recipe_summary_timestamp_tracks_child_only_edits(client, field):
    created = client.post("/api/recipes", json={
        "title": "Versioned recipe", "category": "soup",
        "ingredients": [
            {"ingredient_name": "盐", "is_seasoning": True, "sort_order": 2},
            {"ingredient_name": "西红柿", "quantity": "1", "unit": "个", "is_optional": True, "sort_order": 1},
        ],
        "steps": [{"step_number": 1, "instruction": "煮"}],
    })
    assert created.status_code == 201
    recipe = created.json()
    summary, = client.get("/api/recipes").json()
    assert summary["ingredients"] == recipe["ingredients"] == [
        {"ingredient_name": "西红柿", "normalized_name": "番茄", "quantity": "1", "unit": "个",
         "is_optional": True, "is_seasoning": False, "sort_order": 1, "concept_id": "tomato", "form_id": None},
        {"ingredient_name": "盐", "normalized_name": "盐", "quantity": None, "unit": None,
         "is_optional": False, "is_seasoning": True, "sort_order": 2, "concept_id": "salt", "form_id": None},
    ]
    assert summary["updated_at"] == recipe["updated_at"]
    assert "steps" not in summary

    value = (
        [{"ingredient_name": "土豆"}] if field == "ingredients"
        else [{"step_number": 1, "instruction": "炒"}]
    )
    path = f"/api/recipes/{recipe['id']}"
    edited = client.patch(path, json={field: value})
    assert edited.status_code == 200
    detail = client.get(path).json()
    summary, = client.get("/api/recipes").json()
    assert summary["ingredients"] == detail["ingredients"]
    assert summary["updated_at"] == detail["updated_at"] > recipe["updated_at"]


@pytest.mark.parametrize("endpoint", ["/api/recipes", "/api/recipes/recommendations"])
def test_localized_recipe_reads_add_at_most_one_batch_query(client, db_session, endpoint):
    from stock_manager.api.models import RecipeTranslation

    recipes = [Recipe(title=f"菜谱 {i}", source_path=f"dishes/soup/{i}.md", source_sha256="a" * 64)
               for i in range(30)]
    db_session.add_all(recipes)
    db_session.flush()
    db_session.add_all(
        RecipeTranslation(
            recipe_id=recipe.id, locale="ja", title=f"スープ {index}", steps=[], ingredients=[],
            source_sha256="a" * 64, translator="human", reviewed=True, lexicon_version=1,
        )
        for index, recipe in enumerate(recipes)
    )
    db_session.commit()
    for limit in (2, 30):
        with count_sql() as baseline:
            assert client.get(endpoint, params={"limit": limit}).is_success
        with count_sql() as statements:
            response = client.get(endpoint, params={"limit": limit}, headers={"Accept-Language": "ja"})
        assert response.is_success, response.text
        data = response.json()
        rows = data["recommendations"] if isinstance(data, dict) else data
        assert len(rows) == limit
        assert all(row["title"].startswith("スープ") for row in rows)
        assert len(_selects_from(statements, "recipe_translations")) == 1
        assert len(statements) == len(baseline) + 1

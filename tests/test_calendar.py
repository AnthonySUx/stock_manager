"""Household calendar dates, event ordering, and batched history reads."""

from datetime import date, datetime

import pytest

from stock_manager.api.category_services import get_category_by_slug
from stock_manager.api.models import DiningNote, Item, Meal, MealEntry, Recipe, RecipeUsageHistory, RestockItem
from tests.helpers import make_item_model_data
from tests.test_performance_reads import count_sql

CALENDAR = "/api/calendar"
START = "2026-12-01"
END = "2026-12-03"
ZERO = {"cooked": 0, "purchased": 0, "expiring": 0, "meals_planned": 0, "dining": 0}


def _tokyo(client):
    assert client.patch("/api/settings", json={"default_timezone": "Asia/Tokyo"}).status_code == 200


def _recipe(db, title):
    recipe = Recipe(title=title, category="soup", source_type="user")
    db.add(recipe)
    db.flush()
    return recipe.id


def _cook(db, recipe_id, stamp, *, meal_id=None, kind="cooked"):
    db.add(RecipeUsageHistory(
        recipe_id=recipe_id, created_at=datetime.fromisoformat(stamp), event_type=kind, meal_id=meal_id,
    ))


def _meal(db, day, slot, status="planned", entries=()):
    meal = Meal(date=date.fromisoformat(day), slot=slot, status=status, entries=list(entries))
    db.add(meal)
    db.flush()
    return meal.id


def test_calendar_events_boundaries_order_and_totals(client, db_session):
    db = db_session
    _tokyo(client)
    first = _recipe(db, "Soup")
    second = _recipe(db, "Stew")
    dinner = _meal(db, START, "dinner", entries=[
        MealEntry(position=8, text="Bread"), MealEntry(position=2, recipe_id=first),
    ])
    late = _meal(db, START, "late_night", "skipped")
    lunch = _meal(db, START, "lunch", "done")
    tea = _meal(db, START, "afternoon_tea", "done")
    breakfast = _meal(db, START, "breakfast")
    breakfast_two = _meal(db, START, "breakfast", "skipped")
    _meal(db, "2026-12-04", "lunch")

    _cook(db, second, "2026-12-01T14:30:00")
    _cook(db, first, "2026-11-30T15:00:00", meal_id=dinner)
    _cook(db, first, "2026-11-30T14:59:59")
    _cook(db, first, "2026-12-03T14:59:59")
    _cook(db, second, "2026-12-03T00:00:00")
    _cook(db, first, "2026-12-03T15:00:00")
    _cook(db, first, "2026-12-01T01:00:00", kind="recommended")
    notes = [
        DiningNote(eaten_on=date.fromisoformat(START), title="Lunch", place="Bistro", rating=5),
        DiningNote(eaten_on=date.fromisoformat(START), title="Dinner"),
    ]
    db.add_all(notes)
    need = RestockItem(name="Pasta", label="Dry", needed_now_at=datetime(2026, 11, 30, 15))
    db.add_all([
        need,
        RestockItem(name="Done", status="done", needed_now_at=datetime(2026, 11, 30, 15)),
        RestockItem(name="No timestamp"),
        RestockItem(name="Outside", needed_now_at=datetime(2026, 12, 3, 15)),
    ])
    category = get_category_by_slug(db, "vegetables").id
    stock = [
        Item(**make_item_model_data(
            category_id=category, name=f"Stock {i}", label="Tea" if i == 0 else None, purchase_date=START,
            current_expiration_date=[START, START, "infinite", "2026-12-04", "2026-12-04", "2026-12-04"][i],
            status="consumed" if i == 1 else "active",
        )) for i in range(6)
    ]
    bought_earlier = Item(**make_item_model_data(
        category_id=category, name="Bought earlier", purchase_date="2026-11-30", current_expiration_date=END,
    ))
    db.add_all([*stock, bought_earlier])
    db.commit()

    with count_sql() as queries:
        response = client.get(CALENDAR, params={"from": START, "to": END})
    assert response.status_code == 200, response.text
    assert len(queries) == 7
    assert all(statement.startswith("select ") for statement in queries)
    body = response.json()
    beginning, empty, ending = body["days"]
    assert [day["date"] for day in body["days"]] == [START, "2026-12-02", END]
    assert empty == {"date": "2026-12-02", "events": [], "summary": ZERO}
    assert [event["meal_id"] for event in beginning["events"][:6]] == [
        breakfast, breakfast_two, lunch, tea, dinner, late,
    ]
    assert beginning["events"][4] == {
        "kind": "meal", "meal_id": dinner, "slot": "dinner", "status": "planned",
        "entries": [{"recipe_id": first, "title": "Soup"}, {"recipe_id": None, "title": "Bread"}],
    }
    assert beginning["events"][0]["entries"] == []
    assert beginning["events"][6:] == [
        {"kind": "cooked", "recipe_id": first, "title": "Soup", "meal_id": dinner},
        {"kind": "cooked", "recipe_id": second, "title": "Stew", "meal_id": None},
        {"kind": "dining", "note_id": notes[0].id, "title": "Lunch", "place": "Bistro", "rating": 5},
        {"kind": "dining", "note_id": notes[1].id, "title": "Dinner", "place": None, "rating": None},
        {"kind": "purchased", "count": 6, "items": [
            {"id": item.id, "name": item.name, "label": item.label} for item in stock[:5]
        ]},
        {"kind": "needed_now", "count": 1, "items": [{"id": need.id, "name": "Pasta", "label": "Dry"}]},
        {"kind": "expiring", "count": 1, "items": [{"id": stock[0].id, "name": "Stock 0", "label": "Tea"}]},
    ]
    assert ending["events"] == [
        {"kind": "cooked", "recipe_id": second, "title": "Stew", "meal_id": None},
        {"kind": "cooked", "recipe_id": first, "title": "Soup", "meal_id": None},
        {"kind": "expiring", "count": 1, "items": [
            {"id": bought_earlier.id, "name": "Bought earlier", "label": None},
        ]},
    ]
    assert beginning["summary"] == {**ZERO, "cooked": 2, "purchased": 6, "expiring": 1, "meals_planned": 2, "dining": 2}
    assert ending["summary"] == {**ZERO, "cooked": 2, "expiring": 1}
    assert body["totals"] == {"cooked": 4, "purchased": 6, "expiring": 2, "meals_planned": 2, "dining": 2}
    assert body["top_recipes"] == [
        {"recipe_id": first, "title": "Soup", "count": 2},
        {"recipe_id": second, "title": "Stew", "count": 2},
    ]


def test_utc_midnight_and_tied_cook_times_share_the_right_tokyo_day(client, db_session):
    db = db_session
    _tokyo(client)
    recipe_ids = [_recipe(db, f"Recipe {i}") for i in range(6)]
    _cook(db, recipe_ids[1], "2026-12-01T23:59:59")
    _cook(db, recipe_ids[0], "2026-12-02T00:00:00")
    _cook(db, recipe_ids[1], "2026-12-02T00:00:00")
    for recipe in recipe_ids[2:]:
        _cook(db, recipe, "2026-12-02T00:00:00")
    db.commit()
    response = client.get(CALENDAR, params={"from": "2026-12-02", "to": "2026-12-02"})
    assert response.status_code == 200, response.text
    body = response.json()
    assert [event["recipe_id"] for event in body["days"][0]["events"]] == [recipe_ids[1], *recipe_ids]
    assert [(entry["recipe_id"], entry["count"]) for entry in body["top_recipes"]] == [
        (recipe_ids[1], 2), *((recipe, 1) for recipe in [recipe_ids[0], *recipe_ids[2:5]]),
    ]


@pytest.mark.parametrize(("params", "code"), [
    ({"from": "2026-01-01", "to": "2026-03-04"}, "calendar_range_invalid"),
    ({"from": "2026-01-02", "to": "2026-01-01"}, "calendar_range_invalid"),
    ({"from": "2026-01-01"}, "validation_error"),
    ({"to": "2026-01-01"}, "validation_error"),
    ({"from": "2026-1-1", "to": "2026-01-02"}, "validation_error"),
    ({"from": "2026-01-01", "to": "2026-02-30"}, "validation_error"),
])
def test_invalid_ranges(client, params, code):
    result = client.get(CALENDAR, params=params)
    assert result.status_code == 422 and result.json()["code"] == code
    if code == "calendar_range_invalid":
        assert result.json()["params"] == {"max_days": 62}


def test_62_day_range(client):
    result = client.get(CALENDAR, params={"from": "2026-01-01", "to": "2026-03-03"})
    assert result.status_code == 200, result.text
    assert len(result.json()["days"]) == 62
    assert result.json()["totals"] == ZERO and result.json()["top_recipes"] == []


@pytest.mark.parametrize("day", ["0001-01-01", "9999-12-31"])
def test_calendar_rejects_iso_dates_outside_utc_conversion_range(client, day):
    _tokyo(client)
    result = client.get(CALENDAR, params={"from": day, "to": day})
    assert result.status_code == 422
    assert result.json()["code"] == "calendar_range_invalid"
    assert result.json()["params"] == {"max_days": 62}


@pytest.fixture
def cooked_recipes(client, db_session):
    _tokyo(client)
    cooked = _recipe(db_session, "Soup")
    fresh = _recipe(db_session, "Stew")
    _cook(db_session, cooked, "2026-11-28T15:00:00")
    _cook(db_session, cooked, "2026-12-01T15:00:00")
    _cook(db_session, cooked, "2026-12-03T15:00:00", kind="favorited")
    _cook(db_session, fresh, "2026-12-01T15:00:00", kind="recommended")
    db_session.commit()
    member = client.post("/api/members", json={"name": "Diner", "color": "#123456"}).json()
    return cooked, fresh, {"X-Member-Id": str(member["id"])}


def test_meal_entry_dates_on_reads_and_mutations(client, cooked_recipes):
    cooked, fresh, headers = cooked_recipes
    result = client.post("/api/meals", json={
        "date": START, "slot": "dinner",
        "entries": [{"recipe_id": cooked}, {"recipe_id": fresh}, {"text": "Bread"}],
    })
    assert result.status_code == 201, result.text
    payload = result.json()
    path = f"/api/meals/{payload['id']}"
    first, second, third = [entry["id"] for entry in payload["entries"]]

    def dates(response):
        return {entry["id"]: entry["last_cooked_on"] for entry in response["entries"]}

    expected = {first: "2026-12-02", second: None, third: None}
    assert dates(payload) == expected
    assert dates(client.get(path).json()) == expected
    assert dates(client.patch(path, json={"note": "Dinner"}).json()) == expected
    assert dates(client.put(path + "/entries/order", json={"entry_ids": [second, third, first]}).json()) == expected
    vote = client.put(f"{path}/entries/{first}/vote", headers=headers, json={"value": "want"})
    assert vote.status_code == 200 and vote.json()["last_cooked_on"] == "2026-12-02"
    added = client.post(path + "/entries", json={"recipe_id": cooked})
    expected[added.json()["entries"][-1]["id"]] = "2026-12-02"
    assert dates(added.json()) == expected
    assert dates(client.post(path + "/status", json={"status": "done"}).json()) == expected

    another = client.post("/api/meals", json={"date": END, "slot": "lunch", "entries": [
        {"recipe_id": fresh}, {"recipe_id": cooked},
    ]}).json()
    with count_sql() as queries:
        response = client.get("/api/meals", params={"from": START, "to": END})
    result = {meal["id"]: meal for meal in response.json()}
    assert dates(result[payload["id"]]) == expected
    assert [entry["last_cooked_on"] for entry in result[another["id"]]["entries"]] == [None, "2026-12-02"]
    history_queries = [query for query in queries if "from recipe_usage_history" in query]
    # One batched query for the recipes' last cooked dates, one for what was cooked in these meals (not one per meal)
    assert len(history_queries) == 2
    assert sum("group by recipe_usage_history.recipe_id" in query for query in history_queries) == 1
    assert sum("recipe_usage_history.meal_id in" in query for query in history_queries) == 1


def test_wish_dates_on_reads_and_mutations(client, cooked_recipes):
    cooked, fresh, headers = cooked_recipes
    wishes = [
        client.post("/api/wishes", headers=headers, json=content).json()
        for content in ({"recipe_id": cooked}, {"recipe_id": fresh}, {"text": "Bread"}, {"recipe_id": cooked})
    ]
    first, second, text, last = wishes
    assert [wish["last_cooked_on"] for wish in wishes] == ["2026-12-02", None, None, "2026-12-02"]
    with count_sql() as queries:
        listed = client.get("/api/wishes").json()
    assert {wish["id"]: wish["last_cooked_on"] for wish in listed} == {
        wish["id"]: wish["last_cooked_on"] for wish in wishes
    }
    assert sum("from recipe_usage_history" in query for query in queries) == 1
    voted = client.put(f"/api/wishes/{first['id']}/vote", headers=headers, json={"value": "want"})
    assert voted.json()["last_cooked_on"] == "2026-12-02"
    planned = client.post(f"/api/wishes/{first['id']}/plan", json={"date": END, "slot": "dinner"})
    assert planned.json()["last_cooked_on"] == "2026-12-02"
    dismissed = client.post(f"/api/wishes/{last['id']}/dismiss")
    assert dismissed.json()["last_cooked_on"] == "2026-12-02"
    assert second["last_cooked_on"] is None and text["last_cooked_on"] is None

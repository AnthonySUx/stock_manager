"""Household meal planning and recipe cooking links."""

import asyncio
from concurrent.futures import ThreadPoolExecutor, TimeoutError
from datetime import date
from threading import Event

import pytest
from sqlalchemy import event, select
from sqlalchemy.orm import Session

from stock_manager.api import meal_services
from stock_manager.api.activity import Actor
from stock_manager.api.errors import APIError
from stock_manager.api.meal_schemas import MealEntryInput, MealUpdate
from stock_manager.api.models import MealEntry, RecipeUsageHistory
from stock_manager.api.routers import meals


def _recipe(client, title="Soup"):
    response = client.post("/api/recipes", json={"title": title, "category": "soup"})
    assert response.status_code == 201, response.text
    return response.json()["id"]


def _meal(client, entries=(), *, headers=None, **fields):
    response = client.post("/api/meals", json={
        "date": "2026-11-29", "slot": "dinner", "entries": list(entries), **fields,
    }, headers=headers)
    assert response.status_code == 201, response.text
    return response.json()


def _set_status(client, meal_id, status):
    response = client.post(f"/api/meals/{meal_id}/status", json={"status": status})
    assert response.status_code == 200, response.text
    return response.json()


def test_create_move_add_reorder_delete_and_status(client):
    recipe = _recipe(client)
    member = client.post("/api/members", json={"name": "Alex", "color": "#123456"}).json()
    meal = _meal(client, [{"recipe_id": recipe}, {"text": " 想出去吃 "}],
                 headers={"X-Member-Id": str(member["id"])})
    path = f"/api/meals/{meal['id']}"
    assert meal["created_by_member_id"] == member["id"]
    assert [(e["title"], e["position"]) for e in meal["entries"]] == [("Soup", 0), ("想出去吃", 1)]

    response = client.patch(path, json={"date": "2026-11-30", "slot": "lunch", "note": "Moved"})
    assert response.status_code == 200
    moved = response.json()
    assert (moved["date"], moved["slot"], moved["note"]) == ("2026-11-30", "lunch", "Moved")
    added = client.post(f"{path}/entries", json={"text": "Side"})
    assert added.status_code == 201, added.text
    ids = [entry["id"] for entry in added.json()["entries"]]
    for invalid in ([ids[0]], [ids[0], ids[0], ids[1]], [*ids[:2], 9999]):
        response = client.put(f"{path}/entries/order", json={"entry_ids": invalid})
        assert (response.status_code, response.json()["code"]) == (422, "meal_entry_order_invalid")
    reversed_ids = list(reversed(ids))
    result = client.put(f"{path}/entries/order", json={"entry_ids": reversed_ids}).json()
    assert [(e["id"], e["position"]) for e in result["entries"]] == list(zip(reversed_ids, range(3)))

    for status in ("skipped", "done", "planned"):
        assert _set_status(client, meal["id"], status)["status"] == status
    assert client.delete(f"{path}/entries/{ids[1]}").status_code == 204
    assert [e["id"] for e in client.get(path).json()["entries"]] == [ids[2], ids[0]]
    assert client.delete(path).status_code == 204
    assert client.get(path).json()["code"] == "meal_not_found"


def test_default_date_range_and_slot_order(client, monkeypatch):
    monkeypatch.setattr("stock_manager.api.meal_services.today", lambda db: date(2026, 11, 29))
    past_planned = _meal(client, date="2026-11-22")
    past_done = _meal(client, date="2026-11-23")
    _set_status(client, past_done["id"], "done")
    dinner = _meal(client)
    dinner2 = _meal(client)
    breakfast = _meal(client, slot="breakfast")
    week = _meal(client, date="2026-12-06")
    _meal(client, date="2026-12-07")
    assert [meal["id"] for meal in client.get("/api/meals").json()] == [
        past_planned["id"], breakfast["id"], dinner["id"], dinner2["id"], week["id"],
    ]
    range_response = client.get("/api/meals", params={"from": "2026-11-23", "to": "2026-11-23"})
    assert [meal["id"] for meal in range_response.json()] == [past_done["id"]]
    for start, end in (("2026-10-01", "2026-12-02"), ("2026-12-03", "2026-12-02")):
        response = client.get("/api/meals", params={"from": start, "to": end})
        assert (response.status_code, response.json()["code"]) == (422, "meal_date_range_invalid")


@pytest.mark.parametrize("entry", [
    {"recipe_id": 1, "text": "Both"}, {}, {"recipe_id": 999}, {"recipe_id": 2**90},
])
def test_invalid_entry_returns_422(client, entry):
    response = client.post("/api/meals", json={
        "date": "2026-11-29", "slot": "dinner", "entries": [entry],
    })
    assert (response.status_code, response.json()["code"]) == (422, "meal_entry_invalid")


def test_recipe_deletion_preserves_historical_entry_titles(client):
    title = "菜" * 105
    recipe = _recipe(client, title)
    meals = [_meal(client, [{"recipe_id": recipe}]) for _ in range(3)]
    for meal, status in zip(meals[1:], ("done", "skipped")):
        _set_status(client, meal["id"], status)
    assert client.delete(f"/api/recipes/{recipe}").status_code == 200
    entries = [client.get(f"/api/meals/{meal['id']}").json()["entries"] for meal in meals]
    assert entries[0] == []
    for historical, in entries[1:]:
        assert (historical["recipe_id"], historical["text"], historical["title"]) == (
            None, title[:100], title[:100],
        )


def test_meal_cook_counts_entries_with_repeated_recipe_and_clears_deleted_link(client, db_session):
    first = _recipe(client)
    second = _recipe(client, "Salad")
    meal = _meal(client, [{"recipe_id": first}, {"recipe_id": first}, {"recipe_id": second}])
    meal_id = meal["id"]
    path = f"/api/meals/{meal_id}"
    first_cook = f"/api/recipes/{first}/cook"
    second_cook = f"/api/recipes/{second}/cook"
    payload = {"meal_id": meal_id}
    assert client.post(first_cook, json={}).status_code == 200
    assert client.post(first_cook, json=payload).status_code == 200
    assert client.post(second_cook, json=payload).status_code == 200
    assert client.get(path).json()["status"] == "planned"
    assert client.post(first_cook, json=payload).status_code == 200
    assert client.get(path).json()["status"] == "done"
    assert client.post(first_cook, json=payload).json()["code"] == "meal_not_planned"
    assert db_session.query(RecipeUsageHistory).filter_by(meal_id=meal_id).count() == 3
    assert client.delete(path).status_code == 204
    assert db_session.query(RecipeUsageHistory).filter_by(meal_id=None).count() == 4


def test_entry_cooked_flag_belongs_to_its_meal(client):
    rice = _recipe(client, "Rice")
    lunch = _meal(client, [{"recipe_id": rice}, {"recipe_id": rice}], slot="lunch")
    dinner = _meal(client, [{"recipe_id": rice}])
    assert client.post(f"/api/recipes/{rice}/cook", json={"meal_id": lunch["id"]}).status_code == 200

    lunch_entries = client.get(f"/api/meals/{lunch['id']}").json()["entries"]
    assert [e["cooked"] for e in lunch_entries] == [True, False]
    dinner_entry = client.get(f"/api/meals/{dinner['id']}").json()["entries"][0]
    assert dinner_entry["cooked"] is False
    # last_cooked_on belongs to the recipe, so it is set on both meals
    assert dinner_entry["last_cooked_on"] == lunch_entries[0]["last_cooked_on"]
    listed = {m["id"]: m for m in client.get("/api/meals", params={"from": "2026-11-29", "to": "2026-11-29"}).json()}
    assert [e["cooked"] for e in listed[lunch["id"]]["entries"]] == [True, False]
    member = client.post("/api/members", json={"name": "Alex", "color": "#123456"}).json()
    vote = client.put(f"/api/meals/{lunch['id']}/entries/{lunch_entries[0]['id']}/vote", json={"value": "want"},
                      headers={"X-Member-Id": str(member["id"])})
    assert vote.status_code == 200, vote.text
    assert vote.json()["cooked"] is True


def test_invalid_meal_links_do_not_record_a_cook(client, db_session):
    recipe = _recipe(client)
    text_meal = _meal(client, [{"text": "Takeout"}])
    path = f"/api/recipes/{recipe}/cook"
    for meal_id, status, code in (
        (9999, 404, "meal_not_found"), (text_meal["id"], 422, "meal_recipe_mismatch"),
    ):
        response = client.post(path, json={"meal_id": meal_id})
        assert (response.status_code, response.json()["code"]) == (status, code)
    assert db_session.query(RecipeUsageHistory).count() == 0
    assert client.get(f"/api/meals/{text_meal['id']}").json()["status"] == "planned"


@pytest.mark.parametrize("note", [None, " \t "])
def test_removing_last_entry_can_move_empty_meal_to_trash(client, note):
    meal = _meal(client, [{"text": "汤"}], note=note)
    meal_id = meal["id"]
    path = f"/api/meals/{meal_id}"
    assert client.delete(
        f"{path}/entries/{meal['entries'][0]['id']}", params={"delete_empty_meal": "true"},
    ).status_code == 204
    assert client.get(path).status_code == 404
    assert any(row["type"] == "meal" and row["id"] == meal_id for row in client.get("/api/trash").json())
    assert client.post(f"/api/trash/meal/{meal_id}/restore").status_code == 200
    assert client.get(path).json()["entries"] == []


@pytest.mark.parametrize(
    ("other_entries", "note", "query"),
    [
        ([{"text": "饺子"}], None, {"delete_empty_meal": "true"}),
        ([], "不要放葱", {"delete_empty_meal": "true"}),
        ([], None, {}),
        ([], None, {"delete_empty_meal": "false"}),
    ],
)
def test_removing_entry_keeps_meal_with_content_or_without_opt_in(client, other_entries, note, query):
    meal = _meal(client, [{"text": "汤"}, *other_entries], note=note)
    path = f"/api/meals/{meal['id']}"
    assert client.delete(f"{path}/entries/{meal['entries'][0]['id']}", params=query).status_code == 204
    remaining = client.get(path)
    assert remaining.status_code == 200
    assert remaining.json()["entries"] == meal["entries"][1:]
    assert remaining.json()["note"] == note


@pytest.mark.parametrize("db_engine", ["file"], indirect=True)
@pytest.mark.parametrize("family_edit", ["entry", "note"])
def test_removing_last_entry_sees_commit_after_its_initial_read(
    client, db_session, db_engine, monkeypatch, family_edit,
):
    meal = _meal(client, [{"text": "汤"}])
    meal_id, entry_id = meal["id"], meal["entries"][0]["id"]
    space_id = db_session.info["space_id"]
    actor = Actor(None, "concurrent-meal-test")
    initial_read = Event()
    edit_committed = Event()
    original_get_meal = meal_services.get_meal

    def pause_removal_before_lock(db, requested_id, *, for_update=False):
        if db.info.get("pause_before_meal_lock") and for_update:
            # 固定 MySQL 快照并缓存对象，让家人在删除方取锁前提交。
            cached = original_get_meal(db, requested_id)
            assert len(cached.entries) == 1 and cached.note is None
            initial_read.set()
            assert edit_committed.wait(10)
            assert len(cached.entries) == 1 and cached.note is None
        return original_get_meal(db, requested_id, for_update=for_update)

    monkeypatch.setattr(meal_services, "get_meal", pause_removal_before_lock)

    def remove():
        with Session(db_engine, autoflush=False, info={"space_id": space_id, "pause_before_meal_lock": True}) as db:
            return meals.delete_entry(actor, meal_id, entry_id, db, delete_empty_meal=True)

    with ThreadPoolExecutor(max_workers=1) as pool:
        removal = pool.submit(remove)
        try:
            assert initial_read.wait(10)
            assert not removal.done()
            with Session(db_engine, autoflush=False, info={"space_id": space_id}) as db:
                if family_edit == "entry":
                    asyncio.run(meals.add_entry(actor=actor, meal_id=meal_id, data=MealEntryInput(text="饺子"), db=db))
                else:
                    meals.update_meal(actor, meal_id, MealUpdate(note="不要放葱"), db)
        finally:
            edit_committed.set()
        assert removal.result(timeout=10).status_code == 204

    remaining = client.get(f"/api/meals/{meal_id}")
    assert remaining.status_code == 200
    assert [row["text"] for row in remaining.json()["entries"]] == (["饺子"] if family_edit == "entry" else [])
    assert remaining.json()["note"] == ("不要放葱" if family_edit == "note" else None)


@pytest.mark.parametrize("db_engine", ["file"], indirect=True)
def test_concurrent_append_cannot_write_into_meal_being_trashed(client, db_session, db_engine):
    meal = _meal(client, [{"text": "汤"}])
    meal_id, entry_id = meal["id"], meal["entries"][0]["id"]
    space_id = db_session.info["space_id"]
    actor = Actor(None, "concurrent-meal-test")
    delete_before_commit = Event()
    allow_commit = Event()
    append_at_lock = Event()

    def remove():
        with Session(db_engine, autoflush=False, info={"space_id": space_id}) as db:
            @event.listens_for(db, "before_commit")
            def pause_before_commit(session):
                # 餐和条目的删除都已发到数据库，但事务仍持有锁。
                session.flush()
                delete_before_commit.set()
                assert allow_commit.wait(10)

            return meals.delete_entry(actor, meal_id, entry_id, db, delete_empty_meal=True)

    def append():
        with Session(db_engine, autoflush=False, info={"space_id": space_id}) as db:
            @event.listens_for(db.connection(), "before_cursor_execute")
            def signal_lock(_conn, _cursor, statement, _params, _context, _many):
                if statement.startswith("UPDATE meals") or ("FOR UPDATE" in statement and "FROM meals" in statement):
                    append_at_lock.set()

            return asyncio.run(meals.add_entry(actor=actor, meal_id=meal_id, data=MealEntryInput(text="饺子"), db=db))

    with ThreadPoolExecutor(max_workers=2) as pool:
        removal = pool.submit(remove)
        try:
            assert delete_before_commit.wait(10)
            addition = pool.submit(append)
            assert append_at_lock.wait(10)
            with pytest.raises(TimeoutError):
                addition.result(timeout=0.2)
        finally:
            allow_commit.set()
        assert removal.result(timeout=10).status_code == 204
        with pytest.raises(APIError) as error:
            addition.result(timeout=10)
        assert error.value.status_code == 404
        assert error.value.code == "meal_not_found"

    assert client.get(f"/api/meals/{meal_id}").status_code == 404
    with db_engine.connect() as connection:
        assert connection.scalar(select(MealEntry.__table__.c.id).where(MealEntry.meal_id == meal_id)) is None

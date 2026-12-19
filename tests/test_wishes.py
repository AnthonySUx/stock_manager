"""Household wishes and votes on wishes and meal entries."""

from datetime import date

import pytest

from stock_manager.api.models import MealEntryVote


def _member(client, name):
    response = client.post("/api/members", json={"name": name, "color": "#123456"})
    assert response.status_code == 201, response.text
    member_id = response.json()["id"]
    return member_id, {"X-Member-Id": str(member_id)}


def _wish(client, headers, **fields):
    response = client.post("/api/wishes", headers=headers, json=fields)
    assert response.status_code == 201, response.text
    return response.json()


def _meal(client, *entries):
    response = client.post("/api/meals", json={
        "date": "2026-11-30", "slot": "dinner", "entries": entries,
    })
    assert response.status_code == 201, response.text
    return response.json()


def _recipe(client, title="Soup"):
    response = client.post("/api/recipes", json={"title": title, "category": "soup"})
    assert response.status_code == 201, response.text
    return response.json()["id"]


def _vote(client, path, headers, value):
    return client.put(path, headers=headers, json={"value": value})


def test_wishes_require_actor_and_list_past_targets(client, monkeypatch):
    monkeypatch.setattr("stock_manager.api.localization.today", lambda db: date(2026, 11, 29))
    member_id, headers = _member(client, "Alice")
    missing = client.post("/api/wishes", json={"text": "Soup"})
    assert (missing.status_code, missing.json()["code"]) == (422, "member_required")
    invalid = client.post("/api/wishes", headers=headers, json={"recipe_id": 999})
    assert (invalid.status_code, invalid.json()["code"]) == (422, "wish_entry_invalid")

    current = _wish(client, headers, text="Soup", target_date="2026-11-29")
    past = _wish(client, headers, text="  Takeout  ", target_date="2026-11-27")
    assert current["proposed_by_member_id"] == member_id
    assert current["past_target"] is False
    assert (past["text"], past["past_target"]) == ("Takeout", True)
    assert client.get("/api/wishes").json() == [current, past]
    response = client.post(f"/api/wishes/{past['id']}/dismiss")
    assert response.status_code == 200
    assert response.json()["status"] == "dismissed"
    assert client.get("/api/wishes").json() == [current]
    assert client.get("/api/wishes?status=dismissed").json() == [response.json()]


def test_wish_titles_follow_recipe_names_or_use_text(client):
    _, headers = _member(client, "Alice")
    recipe = _recipe(client, "Soup")
    recipe_wish = _wish(client, headers, recipe_id=recipe)
    text_wish = _wish(client, headers, text="Takeout")
    assert (recipe_wish["title"], text_wish["title"]) == ("Soup", "Takeout")

    updated = client.patch(f"/api/recipes/{recipe}", json={"title": "Tomato soup"})
    assert updated.status_code == 200, updated.text
    response = client.get("/api/wishes")
    assert response.status_code == 200
    assert {wish["id"]: wish["title"] for wish in response.json()} == {
        recipe_wish["id"]: "Tomato soup",
        text_wish["id"]: "Takeout",
    }


def test_wish_vote_replace_remove_and_archive(client):
    alice, alice_headers = _member(client, "Alice")
    bob, bob_headers = _member(client, "Bob")
    wish = _wish(client, alice_headers, text="Soup")
    path = f"/api/wishes/{wish['id']}/vote"
    assert _vote(client, path, {}, "want").json()["code"] == "member_required"
    assert client.delete(path).json()["code"] == "member_required"
    assert _vote(client, path, alice_headers, "maybe").status_code == 422
    for value in ("want", "neutral", "not_want"):
        response = _vote(client, path, alice_headers, value)
        assert response.status_code == 200, response.text
        vote, = response.json()["votes"]
        assert vote["member_id"] == alice
        assert vote["value"] == value
        assert response.json()["vote_counts"] == {
            kind: int(kind == value) for kind in ("want", "neutral", "not_want")
        }

    assert _vote(client, path, bob_headers, "want").status_code == 200
    client.post(f"/api/members/{bob}/archive")
    listed, = client.get("/api/wishes").json()
    assert listed["vote_counts"] == {"want": 1, "neutral": 0, "not_want": 1}
    assert [(vote["member_id"], vote["member_archived"]) for vote in listed["votes"]] == [
        (alice, False), (bob, True),
    ]
    assert _vote(client, path, bob_headers, "neutral").json()["code"] == "member_invalid"
    assert client.delete(path, headers=alice_headers).status_code == 204
    assert len(client.get("/api/wishes").json()[0]["votes"]) == 1


def test_plan_recipe_wish_copies_votes_and_checks_target(client):
    alice, headers = _member(client, "Alice")
    bob, bob_headers = _member(client, "Bob")
    recipe = _recipe(client)
    wish = _wish(client, headers, recipe_id=recipe)
    path = f"/api/wishes/{wish['id']}"
    _vote(client, f"{path}/vote", headers, "want")
    source = _vote(client, f"{path}/vote", bob_headers, "not_want").json()
    client.post(f"/api/members/{bob}/archive")

    meal = _meal(client, {"text": "Side"})
    meal_id = meal["id"]
    for body in ({}, {"meal_id": meal_id, "date": "2026-11-30"}, {"date": "2026-11-30"}):
        assert client.post(f"{path}/plan", json=body).status_code == 422
    client.post(f"/api/meals/{meal_id}/status", json={"status": "done"})

    response = client.post(f"{path}/plan", json={"meal_id": meal_id})
    assert response.status_code == 200, response.text
    assert (response.json()["status"], response.json()["meal_id"]) == ("planned", meal_id)
    reopened = client.get(f"/api/meals/{meal_id}").json()
    assert reopened["status"] == "planned"
    existing, entry = reopened["entries"]
    assert existing == meal["entries"][0]
    assert entry["recipe_id"] == recipe
    assert entry["vote_counts"] == {"want": 1, "neutral": 0, "not_want": 1}
    assert entry["votes"] == [{**vote, "member_archived": vote["member_id"] == bob}
                              for vote in source["votes"]]
    assert {vote["member_id"] for vote in entry["votes"]} == {alice, bob}
    assert client.get("/api/wishes?status=planned").json() == [response.json()]
    assert client.post(f"{path}/plan", json={"meal_id": meal_id}).json()["code"] == "wish_not_open"
    assert _vote(client, f"{path}/vote", headers, "neutral").json()["code"] == "wish_not_open"
    assert client.delete(f"{path}/vote", headers=headers).json()["code"] == "wish_not_open"


def test_plan_free_text_wish_into_new_meal(client):
    member_id, headers = _member(client, "Alice")
    wish = _wish(client, headers, text="Takeout")
    response = client.post(f"/api/wishes/{wish['id']}/plan", headers=headers, json={
        "date": "2026-12-01", "slot": "lunch",
    })
    assert response.status_code == 200, response.text
    meal = client.get(f"/api/meals/{response.json()['meal_id']}").json()
    entry, = meal["entries"]
    assert (meal["date"], meal["slot"], meal["created_by_member_id"]) == (
        "2026-12-01", "lunch", member_id,
    )
    assert (entry["text"], entry["recipe_id"]) == ("Takeout", None)


def test_meal_entry_votes_survive_moves_and_archive_then_cascade(client, db_session):
    member_id, headers = _member(client, "Alice")
    recipe = _recipe(client)
    meal = _meal(client, {"recipe_id": recipe}, {"text": "Side"})
    wrong_meal = _meal(client)
    meal_url = f"/api/meals/{meal['id']}"
    first, second = (entry["id"] for entry in meal["entries"])
    first_path = f"{meal_url}/entries/{first}/vote"
    second_path = f"{meal_url}/entries/{second}/vote"
    assert _vote(client, first_path, {}, "want").json()["code"] == "member_required"
    assert client.delete(first_path).json()["code"] == "member_required"
    assert _vote(client, f"/api/meals/{wrong_meal['id']}/entries/{first}/vote",
                 headers, "want").status_code == 404

    assert _vote(client, first_path, headers, "want").status_code == 200
    assert _vote(client, second_path, headers, "neutral").status_code == 200
    assert _vote(client, first_path, headers, "not_want").json()["vote_counts"]["not_want"] == 1
    assert client.delete(first_path, headers=headers).status_code == 204
    assert _vote(client, first_path, headers, "want").status_code == 200
    assert _vote(client, second_path, headers, "other").status_code == 422

    client.patch(meal_url, json={"date": "2026-12-02", "slot": "breakfast"})
    ordered = client.put(f"{meal_url}/entries/order", json={"entry_ids": [second, first]})
    assert [(entry["id"], entry["votes"][0]["value"]) for entry in ordered.json()["entries"]] == [
        (second, "neutral"), (first, "want"),
    ]

    for status in ("done", "skipped"):
        updated = client.post(f"{meal_url}/status", json={"status": status})
        assert updated.json()["entries"][0]["vote_counts"]["neutral"] == 1
        assert _vote(client, first_path, headers, "want").json()["code"] == "meal_not_planned"
        assert client.delete(second_path, headers=headers).json()["code"] == "meal_not_planned"

    client.post(f"/api/members/{member_id}/archive")
    listed, = client.get("/api/meals?from=2026-12-02&to=2026-12-02").json()
    assert listed["entries"][0]["votes"][0]["member_archived"] is True
    assert listed["entries"][0]["vote_counts"]["neutral"] == 1
    assert client.delete(f"{meal_url}/entries/{first}").status_code == 204
    assert db_session.query(MealEntryVote).count() == 1
    assert client.delete(meal_url).status_code == 204
    assert db_session.query(MealEntryVote).count() == 0


def test_deleting_recipe_converts_wish_to_text_and_keeps_votes(client):
    _, headers = _member(client, "Alice")
    title = "菜" * 105
    recipe = _recipe(client, title)
    wish = _wish(client, headers, recipe_id=recipe)
    _vote(client, f"/api/wishes/{wish['id']}/vote", headers, "want")

    assert client.delete(f"/api/recipes/{recipe}").status_code == 200
    listed, = client.get("/api/wishes").json()
    assert (listed["recipe_id"], listed["text"]) == (None, title[:100])
    assert listed["vote_counts"]["want"] == 1


@pytest.mark.parametrize("status", ["planned", "dismissed"])
def test_closed_wish_does_not_reopen_done_meal(client, status):
    _, headers = _member(client, "Alice")
    wish = _wish(client, headers, text="Soup")
    path = f"/api/wishes/{wish['id']}"
    if status == "planned":
        assert client.post(f"{path}/plan", json={"date": "2026-12-01", "slot": "lunch"}).status_code == 200
    else:
        assert client.post(f"{path}/dismiss").status_code == 200
    meal = _meal(client, {"text": "Side"})
    meal_path = f"/api/meals/{meal['id']}"
    done = client.post(f"{meal_path}/status", json={"status": "done"})
    assert done.status_code == 200, done.text

    rejected = client.post(f"{path}/plan", json={"meal_id": meal["id"]})

    assert (rejected.status_code, rejected.json()["code"]) == (409, "wish_not_open")
    assert client.get(meal_path).json() == done.json()


def test_failed_entry_rolls_back_reopening_done_meal(client, monkeypatch):
    from stock_manager.api import meal_services

    _, headers = _member(client, "Alice")
    wish = _wish(client, headers, text="Soup")
    meal = _meal(client, {"text": "Side"})
    meal_path = f"/api/meals/{meal['id']}"
    done = client.post(f"{meal_path}/status", json={"status": "done"})
    assert done.status_code == 200, done.text
    append_entry = meal_services.append_entry

    def append_then_fail(db, meal, data):
        assert meal.status == "planned"
        append_entry(db, meal, data)
        raise RuntimeError("fail after adding the entry")

    monkeypatch.setattr(meal_services, "append_entry", append_then_fail)
    with pytest.raises(RuntimeError, match="fail after adding the entry"):
        client.post(f"/api/wishes/{wish['id']}/plan", json={"meal_id": meal["id"]})

    assert client.get(meal_path).json() == done.json()
    assert client.get("/api/wishes").json() == [wish]

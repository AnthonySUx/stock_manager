"""Unit expectations for stock edits."""

from concurrent.futures import ThreadPoolExecutor, TimeoutError
from inspect import unwrap
from threading import Event
from uuid import uuid4

import pytest
from sqlalchemy import event
from sqlalchemy.orm import Session

from stock_manager.api import activity, schemas
from stock_manager.api.category_services import get_category_by_slug
from stock_manager.api.errors import APIError
from stock_manager.api.models import ActivityLog, Item
from stock_manager.api.routers.items import update_item_endpoint
from tests.helpers import make_item_create_payload


def _stock_path(client, db_session):
    response = client.post("/api/items", json=make_item_create_payload(
        category_id=get_category_by_slug(db_session, "vegetables").id,
        quantity_value=2, quantity_unit="kg", notes="original",
    ))
    assert response.status_code == 201, response.text
    return f"/api/items/{response.json()['id']}"


@pytest.mark.parametrize(("expected", "change"), [
    ("kg", {"quantity_value": 1, "expected_quantity_value": 2}),
    ("kg", {"quantity_unit": "oz"}),
    ("G", {"quantity_unit": "oz"}),
])
def test_stock_edit_rejects_changed_unit_without_writing_other_fields(client, db_session, expected, change):
    path = _stock_path(client, db_session)
    before = client.patch(path, json={"quantity_unit": "g"}).json()
    logs = db_session.query(ActivityLog).count()

    rejected = client.patch(path, json={**change, "expected_quantity_unit": expected, "notes": "stale"})

    assert rejected.status_code == 409
    assert rejected.json()["code"] == "item_quantity_changed"
    assert rejected.json()["params"] == {"quantity": 2, "unit": "g"}
    assert client.get(path).json() == before
    assert db_session.query(ActivityLog).count() == logs


def test_stock_edit_only_compares_units_for_unit_or_quantity_changes(client, db_session):
    path = _stock_path(client, db_session)
    note = client.patch(path, json={"notes": "new", "expected_quantity_unit": "g"})
    assert note.status_code == 200, note.text
    assert note.json()["notes"] == "new"

    unit = client.patch(path, json={"quantity_unit": "g", "expected_quantity_unit": "kg"})
    assert unit.status_code == 200, unit.text
    assert unit.json()["quantity_unit"] == "g"
    log = db_session.query(ActivityLog).filter_by(action="item.update").order_by(ActivityLog.id.desc()).first()
    assert log.changes == {"quantity_unit": ["kg", "g"]}

    stock = client.patch(path, json={"quantity_value": 1, "expected_quantity_value": 2})
    assert stock.status_code == 200, stock.text
    assert (stock.json()["quantity_value"], stock.json()["quantity_unit"]) == (1, "g")


@pytest.mark.parametrize(("body", "status", "code"), [
    ({"quantity_unit": "g", "expected_quantity_unit": None}, 422, "validation_error"),
    ({"quantity_unit": "g", "expected_quantity_unit": "x" * 51}, 422, "validation_error"),
    ({"expected_quantity_unit": "kg"}, 400, "no_fields_to_update"),
    ({"expected_quantity_unit": "kg", "expected_quantity_value": 2}, 400, "no_fields_to_update"),
])
def test_invalid_or_only_expectation_fields_leave_stock_untouched(client, db_session, body, status, code):
    path = _stock_path(client, db_session)
    before = client.get(path).json()
    result = client.patch(path, json=body)
    assert result.status_code == status
    assert result.json()["code"] == code
    assert client.get(path).json() == before


def test_stock_edit_unit_conflict_releases_key_and_success_replays_after_unit_change(client, db_session):
    path = _stock_path(client, db_session)
    headers = {"Idempotency-Key": str(uuid4())}
    assert client.patch(path, json={"quantity_unit": "g"}).is_success
    body = {"quantity_value": 1, "expected_quantity_unit": "kg"}
    rejected = client.patch(path, json=body, headers=headers)
    assert rejected.status_code == 409
    assert rejected.json()["code"] == "item_quantity_changed"

    body["expected_quantity_unit"] = "g"
    saved = client.patch(path, json=body, headers=headers)
    assert saved.status_code == 200, saved.text
    assert client.patch(path, json={"quantity_unit": "oz"}).is_success
    activity_before = db_session.query(ActivityLog).count()

    replay = client.patch(path, json=body, headers=headers)
    assert replay.status_code == 200
    assert replay.headers["Idempotency-Replayed"] == "true"
    assert replay.json() == saved.json()
    stock = client.get(path).json()
    assert (stock["quantity_value"], stock["quantity_unit"]) == (1, "oz")
    assert db_session.query(ActivityLog).count() == activity_before


@pytest.mark.parametrize("db_engine", ["file"], indirect=True)
@pytest.mark.parametrize("first", ["unit", "quantity"])
def test_stock_unit_and_quantity_edits_serialize_after_both_read_old_stock(client, db_session, db_engine, first):
    path = _stock_path(client, db_session)
    item_id = int(path.rsplit("/", 1)[1])
    space_id = db_session.info["space_id"]
    db_session.rollback()
    payloads = {
        "unit": schemas.ItemUpdate(quantity_unit="g", expected_quantity_unit="kg"),
        "quantity": schemas.ItemUpdate(quantity_value=1, expected_quantity_value=2, expected_quantity_unit="kg"),
    }
    second = "quantity" if first == "unit" else "unit"
    ready = {name: Event() for name in payloads}
    proceed = {name: Event() for name in payloads}
    first_before_commit, second_at_lock, release_first = Event(), Event(), Event()

    def edit(name):
        with Session(db_engine, autoflush=False, info={"space_id": space_id}) as db:
            # 保留旧对象和已开始的 MySQL 快照，再让两个事务依次争用写锁。
            cached = db.get(Item, item_id)
            assert (cached.quantity_value, cached.quantity_unit) == (2, "kg")
            if name == first:
                @event.listens_for(db, "before_commit")
                def hold_first(session):
                    session.flush()
                    first_before_commit.set()
                    assert release_first.wait(10)
            else:
                @event.listens_for(db.connection(), "before_cursor_execute")
                def at_second_lock(_conn, _cursor, statement, _params, _context, _many):
                    if statement.startswith("UPDATE items") or ("FROM items" in statement and "FOR UPDATE" in statement):
                        second_at_lock.set()
            ready[name].set()
            assert proceed[name].wait(10)
            try:
                unwrap(update_item_endpoint)(item_id, payloads[name], activity.Actor(None, str(uuid4())), db)
            except APIError as exc:
                return exc
            return None

    with ThreadPoolExecutor(max_workers=2) as pool:
        futures = {name: pool.submit(edit, name) for name in payloads}
        try:
            assert all(signal.wait(10) for signal in ready.values())
            proceed[first].set()
            assert first_before_commit.wait(10)
            proceed[second].set()
            assert second_at_lock.wait(10)
            with pytest.raises(TimeoutError):
                futures[second].result(timeout=0.2)
        finally:
            release_first.set()
            for signal in proceed.values():
                signal.set()
        assert futures[first].result(timeout=10) is None
        result = futures[second].result(timeout=10)

    stock = client.get(path).json()
    assert stock["quantity_unit"] == "g"
    if first == "unit":
        assert result is not None
        assert (result.status_code, result.code, result.params) == (
            409, "item_quantity_changed", {"quantity": 2, "unit": "g"},
        )
        assert stock["quantity_value"] == 2
    else:
        assert result is None
        assert stock["quantity_value"] == 1

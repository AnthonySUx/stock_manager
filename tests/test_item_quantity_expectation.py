"""Stock amount expectations when clearing through consumption."""

from concurrent.futures import ThreadPoolExecutor, TimeoutError
from inspect import unwrap
from threading import Event
from uuid import uuid4

import pytest
from sqlalchemy import event
from sqlalchemy.orm import Session

from stock_manager.api import activity, schemas
from stock_manager.api.errors import APIError
from stock_manager.api.models import Item
from stock_manager.api.routers.items import consume_item_endpoint, update_item_endpoint
from tests.test_item_unit_expectation import _stock_path


def test_clear_stock_detects_change_and_replays_only_after_success(client, db_session):
    path = _stock_path(client, db_session)
    headers = {"Idempotency-Key": str(uuid4())}
    assert client.patch(path, json={"quantity_value": 3, "expected_quantity_value": 2}).is_success

    cleared = client.post(
        f"{path}/consume", json={"quantity": 2, "expected_quantity_value": 2}, headers=headers,
    )
    assert cleared.status_code == 409
    assert cleared.json()["code"] == "item_quantity_changed"
    assert cleared.json()["params"] == {"quantity": 3, "unit": "kg"}
    assert client.get(path).json()["quantity_value"] == 3

    body = {"quantity": 3, "expected_quantity_value": 3.0004, "expected_quantity_unit": "kg"}
    saved = client.post(f"{path}/consume", json=body, headers=headers)
    assert saved.status_code == 200, saved.text
    assert saved.json()["quantity_value"] == 0

    assert client.patch(path, json={"quantity_value": 4, "expected_quantity_value": 0}).is_success
    replay = client.post(f"{path}/consume", json=body, headers=headers)
    assert replay.status_code == 200
    assert replay.headers["Idempotency-Replayed"] == "true"
    assert replay.json() == saved.json()
    assert client.get(path).json()["quantity_value"] == 4


def test_consume_rejects_explicit_null_amount_expectation(client, db_session):
    path = _stock_path(client, db_session)
    result = client.post(f"{path}/consume", json={"quantity": 2, "expected_quantity_value": None})
    assert result.status_code == 422
    assert result.json()["code"] == "validation_error"
    assert client.get(path).json()["quantity_value"] == 2


def test_ordinary_consumption_skips_amount_expectation(client, db_session):
    path = _stock_path(client, db_session)
    for remaining in (1, 0):
        result = client.post(f"{path}/consume", json={"quantity": 1, "expected_quantity_unit": "kg"})
        assert result.status_code == 200, result.text
        assert result.json()["quantity_value"] == remaining


@pytest.mark.parametrize("db_engine", ["file"], indirect=True)
@pytest.mark.parametrize("first", ["clear", "edit"])
def test_clear_and_edit_serialize_after_both_read_old_stock(client, db_session, db_engine, first):
    path = _stock_path(client, db_session)
    item_id = int(path.rsplit("/", 1)[1])
    space_id = db_session.info["space_id"]
    db_session.rollback()
    operations = {
        "clear": (consume_item_endpoint, schemas.ConsumeRequest(quantity=2, expected_quantity_value=2)),
        "edit": (update_item_endpoint, schemas.ItemUpdate(quantity_value=3, expected_quantity_value=2)),
    }
    second = "edit" if first == "clear" else "clear"
    ready = {name: Event() for name in operations}
    proceed = {name: Event() for name in operations}
    first_before_commit, second_at_lock, release_first = Event(), Event(), Event()

    def write(name):
        with Session(db_engine, autoflush=False, info={"space_id": space_id}) as db:
            # 两个事务先缓存旧行，再验证第二个写入必须等到第一个提交。
            cached = db.get(Item, item_id)
            assert cached.quantity_value == 2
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
            endpoint, payload = operations[name]
            try:
                unwrap(endpoint)(item_id, payload, activity.Actor(None, str(uuid4())), db)
            except APIError as exc:
                return exc
            return None

    with ThreadPoolExecutor(max_workers=2) as pool:
        futures = {name: pool.submit(write, name) for name in operations}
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

    quantity = 0 if first == "clear" else 3
    assert result is not None
    assert (result.status_code, result.code, result.params) == (
        409, "item_quantity_changed", {"quantity": quantity, "unit": "kg"},
    )
    assert client.get(path).json()["quantity_value"] == quantity

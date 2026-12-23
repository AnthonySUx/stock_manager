"""Issue #42: POST /api/restock/{id}/done is idempotent and atomic."""

from concurrent.futures import ThreadPoolExecutor, TimeoutError
from datetime import date, timedelta
from inspect import unwrap
from threading import Event
from uuid import uuid4

import pytest

from sqlalchemy import event
from sqlalchemy.orm import Session

from stock_manager.api import activity, schemas
from stock_manager.api.errors import APIError
from stock_manager.api.models import ActivityLog, Item, RestockItem
from stock_manager.api.routers import restock as router
from tests.helpers import (
    make_item_model_data,
    make_restock_create_payload,
    make_restock_model_data,
)


def _cat_id(db_session, slug):
    from stock_manager.api.category_services import get_category_by_slug
    return get_category_by_slug(db_session, slug).id


def _done_payload(db_session, quantity):
    return {
        "purchased_quantity": quantity,
        "owner": "me",
        "purchase_date": date.today().isoformat(),
        "location": "冰箱",
        "unopened_expiration_date": (date.today() + timedelta(days=30)).isoformat(),
        "category_id": _cat_id(db_session, "dairy"),
    }


def _stock_count(db_session, name="鸡蛋"):
    db_session.expire_all()
    return db_session.query(Item).filter(Item.name == name).count()


def _create_restock(client, quantity=12):
    return client.post(
        "/api/restock", json=make_restock_create_payload(quantity_value=quantity)
    ).json()


class TestDoneIsIdempotent:
    def test_repeated_done_creates_one_stock_item(self, client, db_session):
        created = _create_restock(client)
        url = f"/api/restock/{created['id']}/done"
        payload = _done_payload(db_session, 12)

        codes = [client.post(url, json=payload).status_code for _ in range(3)]

        assert codes == [200, 409, 409]
        assert _stock_count(db_session) == 1
        assert client.get(f"/api/restock/{created['id']}").json()["status"] == "done"

    def test_409_detail(self, client, db_session):
        created = _create_restock(client)
        url = f"/api/restock/{created['id']}/done"
        client.post(url, json=_done_payload(db_session, 12))

        response = client.post(url, json=_done_payload(db_session, 12))
        assert response.status_code == 409
        assert response.json()["detail"] == "Restock item is already done"

    def test_partial_then_rest_then_409(self, client, db_session):
        """Partial purchases stay allowed until the item is done."""
        created = _create_restock(client)
        url = f"/api/restock/{created['id']}/done"

        purchase = {**_done_payload(db_session, 5), "remaining_action": "keep"}
        assert client.post(url, json=purchase).status_code == 200
        pending = client.get(f"/api/restock/{created['id']}").json()
        assert (pending["status"], pending["quantity_value"]) == ("pending", 7)

        assert client.post(url, json=_done_payload(db_session, 7)).status_code == 200
        assert client.get(f"/api/restock/{created['id']}").json()["status"] == "done"

        assert client.post(url, json=_done_payload(db_session, 1)).status_code == 409
        assert _stock_count(db_session) == 2

    def test_done_preserves_non_ascii_unit(self, client, db_session):
        response = client.post(
            "/api/restock",
            json=make_restock_create_payload(quantity_value=2, quantity_unit="瓶"),
        )
        assert response.status_code == 201
        row = response.json()
        url = f"/api/restock/{row['id']}"

        response = client.post(f"{url}/done", json={
            **_done_payload(db_session, 1), "remaining_action": "keep",
            "expected_quantity_value": 2, "expected_quantity_unit": "瓶",
        })

        assert response.status_code == 200, response.text
        stock = client.get(f"/api/items/{response.json()['stock_item_id']}").json()
        assert (stock["quantity_value"], stock["quantity_unit"]) == (1, "瓶")
        remaining = client.get(url).json()
        assert (remaining["quantity_value"], remaining["quantity_unit"]) == (1, "瓶")


class TestDoneIsAtomic:
    @pytest.mark.parametrize("original_quantity", [12, None])
    def test_batch_owns_restock_purchase_transaction(self, db_session, original_quantity):
        from stock_manager.api.services import (
            RestockAlreadyDoneError,
            apply_restock_purchase,
            create_restock_item,
        )

        restock = create_restock_item(
            db_session, make_restock_model_data(quantity_value=original_quantity)
        )
        stock_data = make_item_model_data(
            name=restock.name, category_id=_cat_id(db_session, "dairy"), quantity_value=12
        )

        item = apply_restock_purchase(db_session, restock, 12, stock_data)

        item_id = item.id
        assert item_id is not None
        assert restock.status == "done"
        assert restock.done_at is not None
        with pytest.raises(RestockAlreadyDoneError):
            apply_restock_purchase(db_session, restock, 12, stock_data)
        assert db_session.query(Item).count() == 1

        # The rejected duplicate must not unwind the caller's earlier work.
        assert db_session.get(Item, item_id) is item
        assert restock.status == "done"

        db_session.rollback()
        assert db_session.get(Item, item_id) is None
        assert restock.status == "pending"
        assert restock.quantity_value == original_quantity
        assert restock.done_at is None

    def test_stock_failure_leaves_restock_untouched(self, client, db_session, monkeypatch):
        """If creating the stock item fails, the restock update is rolled back."""
        created = _create_restock(client)

        def broken_item(**_kwargs):
            raise RuntimeError("simulated stock insert failure")

        monkeypatch.setattr("stock_manager.api.services.Item", broken_item)
        with pytest.raises(RuntimeError, match="simulated"):
            client.post(
                f"/api/restock/{created['id']}/done", json=_done_payload(db_session, 12)
            )
        monkeypatch.undo()

        db_session.expire_all()
        restock = db_session.get(RestockItem, created["id"])
        assert restock.status == "pending"
        assert restock.quantity_value == 12
        assert restock.done_at is None
        assert _stock_count(db_session) == 0

    def test_stale_read_is_rejected(self, db_session):
        """A restock row changed after it was read is not completed twice."""
        from stock_manager.api.services import (
            RestockAlreadyDoneError,
            complete_restock_purchase,
            create_restock_item,
        )

        restock = create_restock_item(
            db_session, {"name": "鸡蛋", "quantity_value": 12, "status": "pending"}
        )
        # Another request changes the row after we read it (object stays stale).
        db_session.query(RestockItem).filter(RestockItem.id == restock.id).update(
            {RestockItem.quantity_value: 7}, synchronize_session=False
        )

        with pytest.raises(RestockAlreadyDoneError):
            complete_restock_purchase(
                db_session,
                restock,
                12,
                {"name": "鸡蛋", "purchase_date": date.today().isoformat(),
                 "category_id": _cat_id(db_session, "dairy"),
                 "current_expiration_date": "infinite", "status": "active"},
            )
        assert _stock_count(db_session) == 0

    @pytest.mark.parametrize("current_unit", ["KG", "kg "])
    def test_guarded_update_rejects_stale_unit(self, db_session, current_unit):
        from stock_manager.api.services import (
            RestockAlreadyDoneError,
            apply_restock_purchase,
            create_restock_item,
        )

        restock = create_restock_item(
            db_session, make_restock_model_data(quantity_value=2, quantity_unit="kg"),
        )
        stock_data = make_item_model_data(
            name=restock.name, category_id=_cat_id(db_session, "dairy"),
            quantity_value=1, quantity_unit="kg",
        )
        # 只更新数据库中的单位，让已读取的对象继续持有旧值。
        db_session.query(RestockItem).filter(RestockItem.id == restock.id).update(
            {RestockItem.quantity_unit: current_unit}, synchronize_session=False,
        )
        assert restock.quantity_unit == "kg"

        with pytest.raises(RestockAlreadyDoneError):
            apply_restock_purchase(db_session, restock, 1, stock_data)

        assert _stock_count(db_session, restock.name) == 0
        assert (restock.status, restock.quantity_value, restock.quantity_unit) == (
            "pending", 2, current_unit,
        )


@pytest.mark.parametrize("changed", [
    {"quantity_unit": "g"},
    {"quantity_unit": "KG"},
    {"quantity_value": 3},
])
def test_mismatch_leaves_stock_list_and_activity_untouched(client, db_session, changed):
    row = client.post("/api/restock", json={"name": "Flour", "quantity_value": 2, "quantity_unit": "kg"}).json()
    url = f"/api/restock/{row['id']}"
    updated = client.patch(url, json=changed).json()
    log_count = db_session.query(ActivityLog).count()
    response = client.post(f"{url}/done", json={
        **_done_payload(db_session, 1), "remaining_action": "keep",
        "expected_quantity_value": 2, "expected_quantity_unit": "kg",
    })

    assert response.status_code == 409
    assert response.json()["code"] == "restock_quantity_changed"
    assert response.json()["params"] == {"quantity": updated["quantity_value"], "unit": updated["quantity_unit"]}
    assert client.get(url).json() == updated
    assert db_session.query(ActivityLog).count() == log_count
    assert _stock_count(db_session, "Flour") == 0


@pytest.mark.parametrize("with_expectations", [True, False])
def test_matching_purchase_with_unrelated_changes(client, db_session, with_expectations):
    row = client.post("/api/restock", json={"name": "Flour", "quantity_value": 2, "quantity_unit": "kg"}).json()
    url = f"/api/restock/{row['id']}"
    assert client.post(f"{url}/shopping-check").status_code == 200
    assert client.post(f"{url}/needed-now").status_code == 200
    purchase = {**_done_payload(db_session, 1), "remaining_action": "keep"}
    if with_expectations:
        purchase.update(expected_quantity_value=2, expected_quantity_unit="kg")
    response = client.post(f"{url}/done", json=purchase)
    assert response.status_code == 200
    assert response.json()["remaining_quantity"] == 1
    stock = client.get(f"/api/items/{response.json()['stock_item_id']}").json()
    assert (stock["quantity_value"], stock["quantity_unit"]) == (1, "kg")
    restock = client.get(url).json()
    assert (restock["quantity_value"], restock["quantity_unit"]) == (1, "kg")


def test_null_expectations_and_conditional_patch(client, db_session):
    url = f"/api/restock/{client.post('/api/restock', json={'name': 'Flour'}).json()['id']}"
    assert client.patch(url, json={"expected_quantity_unit": None}).status_code == 400
    assert client.patch(url, json={"expected_quantity_unit": None, "quantity_unit": "kg"}).status_code == 200
    response = client.patch(url, json={"expected_quantity_unit": None, "quantity_unit": "g"})
    assert response.status_code == 409
    assert response.json()["params"] == {"quantity": None, "unit": "kg"}

    purchase = {**_done_payload(db_session, 1), "expected_quantity_value": None, "expected_quantity_unit": None}
    assert client.post(f"{url}/done", json=purchase).status_code == 409
    assert client.patch(url, json={"quantity_unit": None, "quantity_value": 2}).status_code == 200
    assert client.post(f"{url}/done", json=purchase).status_code == 409
    assert client.patch(url, json={"quantity_value": None}).status_code == 200
    response = client.post(f"{url}/done", json=purchase)
    assert response.status_code == 200
    stock = client.get(f"/api/items/{response.json()['stock_item_id']}").json()
    assert (stock["quantity_value"], stock["quantity_unit"]) == (1, "pcs")


def test_idempotency_conflict_releases_key_and_replay_ignores_new_quantity(client, db_session):
    row = client.post("/api/restock", json={"name": "Flour", "quantity_value": 2, "quantity_unit": "kg"}).json()
    url = f"/api/restock/{row['id']}"
    headers = {"Idempotency-Key": str(uuid4())}
    purchase = {
        **_done_payload(db_session, 1), "remaining_action": "keep",
        "expected_quantity_value": 2, "expected_quantity_unit": "g",
    }
    rejected = client.post(f"{url}/done", headers=headers, json=purchase)
    assert rejected.status_code == 409
    assert rejected.json()["code"] == "restock_quantity_changed"

    purchase["expected_quantity_unit"] = "kg"
    first = client.post(f"{url}/done", headers=headers, json=purchase)
    assert first.status_code == 200
    assert first.json()["remaining_quantity"] == 1
    assert client.patch(url, json={"quantity_value": 4, "quantity_unit": "g"}).status_code == 200
    replay = client.post(f"{url}/done", headers=headers, json=purchase)
    assert replay.status_code == 200
    assert replay.json() == first.json()
    assert _stock_count(db_session, "Flour") == 1


@pytest.mark.parametrize("db_engine", ["file"], indirect=True)
@pytest.mark.parametrize("winner", ["patch", "done"])
def test_unit_edit_and_purchase_serialize_at_row_lock(db_engine, db_session, client, winner):
    row = client.post("/api/restock", json={"name": "Flour", "quantity_value": 2, "quantity_unit": "kg"}).json()
    item_id = row["id"]
    space_id = db_session.info["space_id"]
    purchase = schemas.RestockDoneRequest(
        **_done_payload(db_session, 1), remaining_action="keep",
        expected_quantity_value=2, expected_quantity_unit="kg",
    )
    db_session.rollback()
    held_lock, loser_at_lock, release = Event(), Event(), Event()

    def locking_statement(context, statement):
        return "restock_items" in statement.lower() and (
            statement.rstrip().endswith("FOR UPDATE")
            or (context.dialect.name == "sqlite" and statement.startswith("UPDATE restock_items"))
        )

    def before_lock(connection, cursor, statement, parameters, context, executemany):
        operation = context.execution_options.get("test_restock_operation")
        if operation and operation != winner and locking_statement(context, statement):
            loser_at_lock.set()

    def after_lock(connection, cursor, statement, parameters, context, executemany):
        if context.execution_options.get("test_restock_operation") == winner and locking_statement(context, statement):
            # 真实数据库已经执行取锁语句，赢家在提交前等待另一会话。
            held_lock.set()
            assert release.wait(10)

    def run(operation):
        with Session(db_engine, autoflush=False, info={"space_id": space_id}) as session:
            session.connection(execution_options={"test_restock_operation": operation})
            actor = activity.Actor(None, str(uuid4()))
            try:
                if operation == "patch":
                    return unwrap(router.edit_restock)(
                        item_id, schemas.RestockItemUpdate(quantity_unit="g"), actor, session,
                    )
                return unwrap(router.done_restock)(item_id, purchase, actor, session)
            except APIError as error:
                return error
            finally:
                session.rollback()

    event.listen(db_engine, "before_cursor_execute", before_lock)
    event.listen(db_engine, "after_cursor_execute", after_lock)
    try:
        with ThreadPoolExecutor(max_workers=2) as pool:
            futures = {winner: pool.submit(run, winner)}
            loser = "done" if winner == "patch" else "patch"
            try:
                assert held_lock.wait(10)
                futures[loser] = pool.submit(run, loser)
                assert loser_at_lock.wait(10)
                with pytest.raises(TimeoutError):
                    futures[loser].result(timeout=0.2)
            finally:
                release.set()
            results = {operation: future.result(timeout=10) for operation, future in futures.items()}
    finally:
        event.remove(db_engine, "before_cursor_execute", before_lock)
        event.remove(db_engine, "after_cursor_execute", after_lock)

    assert not isinstance(results["patch"], APIError)
    current = client.get(f"/api/restock/{item_id}").json()
    stock = db_session.query(Item).filter(Item.name == "Flour").all()
    if winner == "patch":
        assert results["done"].code == "restock_quantity_changed"
        assert results["done"].params == {"quantity": 2, "unit": "g"}
        assert (current["quantity_value"], current["quantity_unit"]) == (2, "g")
        assert stock == []
    else:
        assert results["done"].remaining_quantity == 1
        assert (current["quantity_value"], current["quantity_unit"]) == (1, "g")
        assert [(item.quantity_value, item.quantity_unit) for item in stock] == [(1, "kg")]

"""Space teardown under immediate self-referencing foreign key checks."""

import pytest
from sqlalchemy import select

from stock_manager.api.models import Category, Meal, MealEntry, Recipe, Space, utcnow
from stock_manager.api.space_scope import use_space
from tests.test_accounts import bearer, credentials, register
from tests.test_spaces import _create


@pytest.fixture
def immediate_self_references(db_session):
    if db_session.get_bind().dialect.name != "sqlite":
        return
    connection = db_session.connection()
    # SQLite 在语句结束时检查外键，触发器模拟 InnoDB 的逐行检查。
    for table, column in (("categories", "parent_id"), ("recipes", "base_recipe_id")):
        connection.exec_driver_sql(f"""
            CREATE TRIGGER restrict_{table}_delete BEFORE DELETE ON {table}
            WHEN EXISTS (SELECT 1 FROM {table} WHERE {column} = OLD.id)
            BEGIN
                SELECT RAISE(ABORT, '{table} row is still referenced');
            END
        """)
    db_session.commit()


def _seed_space(db, space_id, global_recipe_id):
    with use_space(db, space_id):
        parent = Category(name="Teardown parent", slug="teardown-parent")
        base = Recipe(title="Local base", source_type="user", base_recipe_id=global_recipe_id)
        fork = Recipe(title="First fork", source_type="user", base_recipe=base)
        db.add_all([
            Category(name="Teardown child", slug="teardown-child", parent=parent),
            Recipe(title="Second fork", source_type="user", base_recipe=fork, deleted_at=utcnow()),
            Meal(date=utcnow().date(), slot="dinner", entries=[MealEntry(position=0, recipe=base)]),
        ])
        db.flush()


@pytest.mark.parametrize("delete_account", [False, True], ids=["last-member-leaves", "delete-account"])
def test_space_teardown(client, db_session, immediate_self_references, delete_account):
    keys = credentials()
    owner = bearer(register(client, **keys).json()["token"])
    other = bearer(register(client, "other@example.test").json()["token"])
    space_id = _create(client, owner)
    other_space_id = _create(client, other)
    personal_id = next(row["id"] for row in client.get("/api/spaces", headers=owner).json()
                       if row["kind"] == "personal")

    global_recipe = Recipe(title="Global base")
    db_session.add(global_recipe)
    db_session.flush()
    for scope_id in (space_id, personal_id, other_space_id):
        _seed_space(db_session, scope_id, global_recipe.id)
    db_session.commit()

    categories = Category.__table__
    recipes = Recipe.__table__
    other_categories = select(categories).where(categories.c.space_id == other_space_id).order_by(categories.c.id)
    preserved_recipes = select(recipes).where(
        (recipes.c.space_id == other_space_id) | recipes.c.space_id.is_(None),
    ).order_by(recipes.c.id)
    expected_categories = db_session.execute(other_categories).all()
    expected_recipes = db_session.execute(preserved_recipes).all()

    if delete_account:
        response = client.request("DELETE", "/api/account", headers=owner, json={"auth_key": keys["auth_key"]})
    else:
        response = client.post(f"/api/spaces/{space_id}/leave", headers=owner)
    assert response.status_code == 204

    assert (db_session.get(Space, personal_id) is None) == delete_account
    assert db_session.get(Space, space_id) is None
    for table in (categories, recipes, Meal.__table__):
        assert not db_session.execute(select(table.c.id).where(table.c.space_id == space_id)).all()
        if delete_account:
            assert not db_session.execute(select(table.c.id).where(table.c.space_id == personal_id)).all()
    assert db_session.get(Space, other_space_id) is not None
    assert db_session.execute(other_categories).all() == expected_categories
    assert db_session.execute(preserved_recipes).all() == expected_recipes

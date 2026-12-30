"""Issue #49: Alembic migrations and the startup schema check.

Runs on a throwaway SQLite file, or on TEST_DATABASE_URL when that points at
another database (it must be an empty, throwaway database: tables are
dropped).
"""

from contextlib import contextmanager
from datetime import datetime
from decimal import Decimal
from io import StringIO

import sqlalchemy as sa
import pytest
from alembic import command
from alembic.autogenerate import compare_metadata
from alembic.migration import MigrationContext
from fastapi.testclient import TestClient
from sqlalchemy import Float, Numeric, create_engine, inspect, text
from sqlalchemy.exc import DBAPIError, IntegrityError

from migrations.space_schema_0024 import tables as old_scope_tables
from stock_manager.api import schema_version
from stock_manager.api.models import Base
from tests.conftest import IS_SQLITE, TEST_DATABASE_URL

APP_TABLES = set(Base.metadata.tables)

# Legacy tables built by hand need an auto-incrementing id on MySQL, as the
# real pre-Alembic tables had; SQLite's INTEGER PRIMARY KEY already is one.
LEGACY_ID = "id INTEGER PRIMARY KEY" + ("" if IS_SQLITE else " AUTO_INCREMENT")
MYSQL_CHECK_VIOLATION = 3819


@contextmanager
def _rejected():
    """Expect a constraint violation.

    SQLite reports CHECK and UNIQUE violations as IntegrityError. MySQL reports
    UNIQUE as IntegrityError but CHECK as OperationalError 3819.
    """
    with pytest.raises(DBAPIError) as caught:
        yield
    error = caught.value
    assert isinstance(error, IntegrityError) or (
        not IS_SQLITE and error.orig.args[0] == MYSQL_CHECK_VIOLATION
    ), error


def _numbers(row):
    return tuple(float(value) if isinstance(value, Decimal) else value for value in row)


def _named_indexes(inspector, table):
    """Indexes created by the migrations (`ix_*`).

    MySQL also lists the indexes it creates for foreign keys and unique
    constraints; those are checked through their constraints instead.
    """
    return {
        entry["name"]: entry["column_names"] for entry in inspector.get_indexes(table)
        if entry["name"].startswith("ix_")
    }


_NOW_DEFAULTS = {"now", "current_timestamp"}


def _compare_server_default(context, inspected_column, metadata_column, inspected_default,
                            metadata_default, rendered_metadata_default):
    """Treat MySQL's CURRENT_TIMESTAMP and (now()) as the same default as func.now()."""
    def normalized(value):
        return "".join(ch for ch in (value or "") if ch not in "()'\"").strip().lower()

    if normalized(inspected_default) in _NOW_DEFAULTS and normalized(rendered_metadata_default) in _NOW_DEFAULTS:
        return False
    return None


def _drop_everything(engine):
    with engine.begin() as connection:
        connection.execute(text("DROP TABLE IF EXISTS email_codes"))
    Base.metadata.drop_all(engine)
    with engine.begin() as connection:
        connection.execute(text("DROP TABLE IF EXISTS alembic_version"))


@pytest.fixture()
def fresh_db(tmp_path):
    """(url, engine) for an empty database."""
    url = f"sqlite:///{tmp_path / 'migrations.db'}" if IS_SQLITE else TEST_DATABASE_URL
    engine = create_engine(url)
    _drop_everything(engine)
    yield url, engine
    _drop_everything(engine)
    engine.dispose()


def _alembic(url):
    config = schema_version.alembic_config()
    config.set_main_option("sqlalchemy.url", url.replace("%", "%%"))
    config.attributes["configure_logger"] = False
    return config


def _legacy_credential_schema(metadata):
    sa.Table(
        "accounts", metadata,
        sa.Column("id", sa.Integer, primary_key=True),
        sa.Column("email", sa.String(254), unique=True, nullable=False),
        sa.Column("display_name", sa.String(100), nullable=False),
        sa.Column("ui_locale", sa.String(5), nullable=False),
        sa.Column("client_salt", sa.String(22), nullable=False),
        sa.Column("client_iterations", sa.Integer, nullable=False),
        sa.Column("auth_hash", sa.String(100), nullable=False),
        sa.Column("email_verified_at", sa.DateTime),
        sa.Column("created_at", sa.DateTime, nullable=False, server_default=sa.func.now()),
    )
    sa.Table(
        "account_sessions", metadata,
        sa.Column("id", sa.Integer, primary_key=True),
        sa.Column("account_id", sa.Integer, sa.ForeignKey("accounts.id", ondelete="CASCADE"), nullable=False, index=True),
        sa.Column("token_hash", sa.String(64), nullable=False, unique=True),
        sa.Column("device_name", sa.String(100), nullable=False),
        sa.Column("created_at", sa.DateTime, nullable=False, server_default=sa.func.now()),
        sa.Column("last_used_at", sa.DateTime, nullable=False, index=True),
    )
    sa.Table(
        "email_codes", metadata,
        sa.Column("id", sa.String(36), primary_key=True),
        sa.Column("purpose", sa.String(16), nullable=False),
        sa.Column("email", sa.String(254), nullable=False),
        sa.Column("account_id", sa.Integer, sa.ForeignKey("accounts.id", ondelete="CASCADE")),
        sa.Column("code_hash", sa.String(64), nullable=False),
        sa.Column("attempts", sa.Integer, nullable=False, server_default="0"),
        sa.Column("expires_at", sa.DateTime, nullable=False, index=True),
        sa.Column("used_at", sa.DateTime),
        sa.Index("ix_email_codes_email_purpose_used", "email", "purpose", "used_at"),
        sa.Index("ix_email_codes_account_purpose_used", "account_id", "purpose", "used_at"),
    )


def _schema_diff(engine, tables=None, *, future_columns=(), before_spaces=False):
    metadata = Base.metadata
    revision = _revision(engine)
    if revision is not None and revision < "0025":
        old = old_scope_tables()
        metadata = sa.MetaData()
        for name, current in Base.metadata.tables.items():
            if name in {"recipe_cover_choices", "recipe_photo_hidden"}:
                continue
            if name == "household_members" and before_spaces:
                current.to_metadata(metadata)
            else:
                original = old.get(name, current)
                (original if len(original.c) > 1 else current).to_metadata(metadata)
    if revision is not None and revision < "0037":
        historical = sa.MetaData()
        _legacy_credential_schema(historical)
        for name, current in metadata.tables.items():
            if name not in {"accounts", "account_sessions", "deleted_subjects"}:
                current.to_metadata(historical)
        metadata = historical
    if before_spaces:
        future_columns = (*future_columns, *(("household_members", key) for key in ("space_id", "account_id", "joined_at")))

    def compare_type(context, inspected, metadata, inspected_type, metadata_type):
        if before_spaces and metadata.table.name == "household_members" and metadata.name == "name":
            return not isinstance(inspected_type, sa.String) or inspected_type.length != 30
        return None

    def compare_default(context, inspected, metadata, inspected_default, metadata_default, rendered):
        if revision is not None and revision < "0028" and context.dialect.name == "mysql" and (
            metadata.table.name, metadata.name
        ) == ("recipes", "updated_at"):
            rendered = "CURRENT_TIMESTAMP"
        return _compare_server_default(context, inspected, metadata, inspected_default, metadata_default, rendered)

    def include_object(obj, name, type_, reflected, compare_to):
        if revision is not None and revision < "0036" and not reflected and type_ == "table" and name == "ai_daily_usage":
            return False
        if revision is not None and revision < "0035" and not reflected and type_ == "table" and name == "stock_holds":
            return False
        if revision is not None and revision < "0034" and not reflected and (
            type_ == "column" and obj.table.name == "items"
            and name in {"daily_usage", "low_stock_days", "restock_quantity", "plan_priority"}
        ):
            return False
        if revision is not None and revision < "0033" and not reflected and type_ == "table" and name == "write_receipts":
            return False
        if revision is not None and revision < "0031" and not reflected and (
            type_ == "column" and (obj.table.name, name) == ("restock_items", "unit_source")
        ):
            return False
        if revision is not None and revision < "0030" and not reflected and (
            (type_ == "table" and name == "recipe_translations")
            or (type_ == "column" and (obj.table.name, name) in {
                ("recipes", "source_sha256"), ("restock_items", "concept_id"),
            })
        ):
            return False
        if revision is not None and revision < "0029" and not reflected and (
            (type_ == "column" and obj.table.name == "recipe_ingredients"
             and name in {"concept_id", "form_id", "lexicon_version"})
            or (type_ == "index" and name == "ix_recipe_ingredients_concept_id")
        ):
            return False
        if revision is not None and revision < "0027" and not reflected and (
            (type_ == "column" and name in {"deleted_at", "deleted_by_member_id"})
            or (type_ == "index" and name.endswith("_deleted_at"))
            or (type_ == "foreign_key_constraint" and (name or "").endswith("_deleted_by"))
        ):
            return False
        if type_ == "column" and not reflected and (obj.table.name, name) in future_columns:
            return False
        if before_spaces and name in {
            "fk_members_space", "fk_members_account", "uq_household_members_space_account",
            "ix_household_members_account_id", "ix_household_members_space_position",
        }:
            return False
        if tables is None:
            return True
        return (name if type_ == "table" else obj.table.name) in tables

    with engine.connect() as connection:
        context = MigrationContext.configure(connection, opts={
            "compare_type": compare_type,
            "compare_server_default": compare_default,
            "include_object": include_object,
        })
        return compare_metadata(context, metadata)


def _revision(engine):
    with engine.connect() as connection:
        return MigrationContext.configure(connection).get_current_revision()


def _head():
    return schema_version.script_directory().get_current_head()


# ─── Migrations ───────────────────────────────────────────────────


def test_upgrade_creates_exactly_the_model_schema(fresh_db):
    url, engine = fresh_db

    command.upgrade(_alembic(url), "head")

    assert set(inspect(engine).get_table_names()) == APP_TABLES | {"alembic_version"}
    assert _schema_diff(engine) == []
    assert _revision(engine) == _head()


def test_upgrade_adopts_a_database_created_before_alembic(fresh_db):
    url, engine = fresh_db
    Base.metadata.create_all(engine)  # what startup used to do
    with engine.begin() as connection:
        space_id, = connection.execute(Base.metadata.tables["spaces"].insert().values(
            kind="shared", name="我家", legacy=True,
        )).inserted_primary_key
        connection.execute(Base.metadata.tables["settings"].insert().values(
            space_id=space_id, key="expiration_reminder_days", value="5", updated_at=sa.func.now(),
        ))

    command.upgrade(_alembic(url), "head")

    assert _revision(engine) == _head()
    assert _schema_diff(engine) == []
    with engine.connect() as connection:
        assert connection.execute(text("SELECT value FROM settings")).scalar() == "5"


def test_upgrade_twice_is_a_no_op(fresh_db):
    url, engine = fresh_db
    command.upgrade(_alembic(url), "head")
    command.upgrade(_alembic(url), "head")
    assert _revision(engine) == _head()


def test_downgrade_to_base_removes_the_tables(fresh_db):
    url, engine = fresh_db
    command.upgrade(_alembic(url), "head")

    command.downgrade(_alembic(url), "base")

    assert set(inspect(engine).get_table_names()) - {"alembic_version"} == set()
    assert _revision(engine) is None


def test_offline_sql_creates_every_table(fresh_db, capsys):
    url, _ = fresh_db
    command.upgrade(_alembic(url), "0036", sql=True)
    sql = capsys.readouterr().out
    for table in APP_TABLES - {"deleted_subjects"} | {"email_codes"}:
        assert f"CREATE TABLE {table}" in sql
    assert "ALTER TABLE categories ADD COLUMN default_shelf_life_days INTEGER" in sql
    assert "UPDATE categories SET default_shelf_life_days" in sql
    with pytest.raises(RuntimeError, match="migration online"):
        command.upgrade(_alembic(url), "0036:head", sql=True)
    assert "DROP TABLE" not in capsys.readouterr().out


def test_migrations_have_a_single_head():
    assert len(schema_version.script_directory().get_heads()) == 1


# ─── Startup check ────────────────────────────────────────────────


class TestStartupCheck:
    def test_at_head_passes(self, fresh_db):
        url, engine = fresh_db
        command.upgrade(_alembic(url), "head")
        schema_version.check_schema_current(engine)

    def test_empty_database(self, fresh_db):
        _, engine = fresh_db
        with pytest.raises(RuntimeError, match="no tables yet.*alembic upgrade head"):
            schema_version.check_schema_current(engine)

    def test_database_created_before_alembic(self, fresh_db):
        _, engine = fresh_db
        Base.metadata.create_all(engine)
        with pytest.raises(RuntimeError, match="before migrations.*alembic upgrade head"):
            schema_version.check_schema_current(engine)

    def test_database_behind_head(self, fresh_db, monkeypatch):
        url, engine = fresh_db
        command.upgrade(_alembic(url), "head")
        real = schema_version.script_directory()
        current = real.get_current_head()

        class NewerScripts:
            def get_current_head(self):
                return "9999"

            def walk_revisions(self):
                return real.walk_revisions()

        monkeypatch.setattr(schema_version, "script_directory", lambda: NewerScripts())
        with pytest.raises(RuntimeError, match=f"revision '{current}'.*needs '9999'.*alembic upgrade head"):
            schema_version.check_schema_current(engine)

    def test_unknown_revision(self, fresh_db):
        _, engine = fresh_db
        with engine.begin() as connection:
            connection.execute(text("CREATE TABLE alembic_version (version_num VARCHAR(32) NOT NULL)"))
            connection.execute(text("INSERT INTO alembic_version VALUES ('abc123')"))
        with pytest.raises(RuntimeError, match="'abc123' is not known"):
            schema_version.check_schema_current(engine)

    def test_api_refuses_to_start_on_an_old_database(self, fresh_db, monkeypatch):
        from stock_manager.api.main import app

        _, engine = fresh_db
        Base.metadata.create_all(engine)
        monkeypatch.setattr("stock_manager.api.main.engine", engine)
        monkeypatch.setenv("API_TOKEN", "t")

        with pytest.raises(RuntimeError, match="alembic upgrade head"):
            with TestClient(app):
                pass
        # Startup must not have created or changed anything.
        assert _revision(engine) is None


# ─── 0002 (#66) ───────────────────────────────────────────────────


def test_0002_converts_ai_saved_recipes_and_drops_the_ai_table(fresh_db):
    url, engine = fresh_db
    command.upgrade(_alembic(url), "0001")
    assert "ai_recipe_recommendations" in inspect(engine).get_table_names()
    with engine.begin() as connection:
        connection.execute(text(
            "INSERT INTO recipes (source_type, source_name, title, is_user_created, created_at, updated_at) "
            "VALUES ('ai_saved', 'AI', 'AI 菜', 0, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP), "
            "('howtocook', 'HowToCook', '口水鸡', 0, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)"
        ))

    command.upgrade(_alembic(url), "0002")

    assert "ai_recipe_recommendations" not in inspect(engine).get_table_names()
    with engine.connect() as connection:
        rows = connection.execute(text(
            "SELECT title, source_type, is_user_created FROM recipes ORDER BY title"
        )).all()
    assert [(r[0], r[1], bool(r[2])) for r in rows] == [
        ("AI 菜", "user", True), ("口水鸡", "howtocook", False),
    ]

    command.downgrade(_alembic(url), "0001")
    assert "ai_recipe_recommendations" in inspect(engine).get_table_names()
    assert _revision(engine) == "0001"


# ─── 0003 (legacy structured categories adoption) ────────────────


def test_0003_repairs_legacy_category_columns_without_losing_rows(fresh_db):
    url, engine = fresh_db
    with engine.begin() as connection:
        connection.execute(text(
            "CREATE TABLE categories ("
            f"{LEGACY_ID}, name VARCHAR(100) NOT NULL, slug VARCHAR(100) NOT NULL UNIQUE, "
            "parent_id INTEGER, recipe_usage VARCHAR(20) NOT NULL DEFAULT 'never', "
            "is_system BOOLEAN NOT NULL DEFAULT 0, sort_order INTEGER NOT NULL DEFAULT 0, "
            "created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP, "
            "updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP)"
        ))
        connection.execute(text(
            "INSERT INTO categories (id, name, slug) VALUES "
            "(1, '食品', 'food'), (8, '其他', 'other'), (9, '蔬菜', 'vegetables'), "
            "(14, '乳制品', 'dairy')"
        ))
        connection.execute(text(
            "CREATE TABLE items ("
            f"{LEGACY_ID}, name VARCHAR(255) NOT NULL, category VARCHAR(100) NOT NULL)"
        ))
        connection.execute(text(
            "INSERT INTO items (id, name, category) VALUES "
            "(1, '牛奶', '乳制品'), (2, '番茄', '蔬菜'), (3, '旧记录', '不存在的分类')"
        ))
        connection.execute(text(
            "CREATE TABLE restock_items ("
            f"{LEGACY_ID}, name VARCHAR(255) NOT NULL, category VARCHAR(100))"
        ))
        connection.execute(text(
            "INSERT INTO restock_items (id, name, category) VALUES "
            "(1, '酸奶', '乳制品'), (2, '待分类', '不存在的分类')"
        ))
        connection.execute(text("CREATE TABLE alembic_version (version_num VARCHAR(32) NOT NULL)"))
        connection.execute(text("INSERT INTO alembic_version VALUES ('0002')"))

    command.upgrade(_alembic(url), "0003")

    inspector = inspect(engine)
    assert {column["name"] for column in inspector.get_columns("items")} == {
        "id", "name", "category_id",
    }
    assert {column["name"] for column in inspector.get_columns("restock_items")} == {
        "id", "name", "category_id",
    }
    with engine.connect() as connection:
        items = connection.execute(text(
            "SELECT name, category_id FROM items ORDER BY id"
        )).all()
        restock = connection.execute(text(
            "SELECT name, category_id FROM restock_items ORDER BY id"
        )).all()
        uncategorized = connection.execute(text(
            "SELECT id FROM categories WHERE slug = 'uncategorized'"
        )).scalar_one()
    assert items == [("牛奶", 14), ("番茄", 9), ("旧记录", uncategorized)]
    assert restock == [("酸奶", 14), ("待分类", None)]
    assert _revision(engine) == "0003"


# ─── 0004 (category shelf-life defaults) ──────────────────────────


def _shelf_life_by_slug(engine):
    with engine.connect() as connection:
        rows = connection.execute(text("SELECT slug, default_shelf_life_days FROM categories"))
        return dict(rows.tuples().all())


def test_0004_backfills_every_system_category(fresh_db):
    from stock_manager.api.category_services import DEFAULT_CATEGORIES

    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0003")
    categories = [{"name": name, "slug": slug} for name, slug, *_ in DEFAULT_CATEGORIES]
    with engine.begin() as connection:
        connection.execute(
            text("INSERT INTO categories (name, slug, is_system) VALUES (:name, :slug, 1)"),
            categories,
        )

    command.upgrade(config, "0004")

    # PR 2 intake plan defaults. Other system categories should stay NULL.
    expected = dict.fromkeys(category["slug"] for category in categories)
    expected.update({
        "vegetables": 7,
        "fruit": 7,
        "meat": 3,
        "seafood": 2,
        "eggs": 30,
        "dairy": 7,
        "staples_grains": 180,
        "soy_products": 5,
        "seasonings_spices": 365,
        "baking": 180,
        "drinks": 180,
        "snacks": 90,
        "frozen_food": 90,
        "canned_packaged": 365,
        "ready_to_eat": 2,
        "baby_food": 30,
        "formula": 365,
        "pet_food": 180,
        "pet_treats": 180,
    })
    assert _shelf_life_by_slug(engine) == expected


def test_0004_upgrade_and_downgrade_preserve_categories(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0003")
    with engine.begin() as connection:
        connection.execute(text(
            "INSERT INTO categories (name, slug, is_system) VALUES "
            "('Vegetables', 'vegetables', 1), ('Formula', 'formula', 1), "
            "('Pet food', 'pet_food', 1), ('Medication', 'medicine', 1), "
            "('Custom drink', 'drinks', 0)"
        ))

    command.upgrade(config, "0004")
    expected = {"vegetables": 7, "formula": 365, "pet_food": 180, "medicine": None, "drinks": None}
    assert _revision(engine) == "0004"
    assert _shelf_life_by_slug(engine) == expected

    command.downgrade(config, "0003")
    assert _revision(engine) == "0003"
    assert "default_shelf_life_days" not in {c["name"] for c in inspect(engine).get_columns("categories")}
    with engine.connect() as connection:
        assert set(connection.execute(text("SELECT slug FROM categories")).scalars()) == expected.keys()

    command.upgrade(config, "0004")
    assert _shelf_life_by_slug(engine) == expected


def test_0004_adopts_existing_column_and_preserves_configured_values(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0003")
    with engine.begin() as connection:
        connection.execute(text("ALTER TABLE categories ADD COLUMN default_shelf_life_days INTEGER"))
        connection.execute(text(
            "INSERT INTO categories (name, slug, is_system, default_shelf_life_days) VALUES "
            "('Vegetables', 'vegetables', 1, 12), ('Eggs', 'eggs', 1, NULL), "
            "('Custom dairy', 'dairy', 0, NULL), ('Custom tea', 'custom-tea', 0, 50)"
        ))

    command.upgrade(config, "0004")

    assert _shelf_life_by_slug(engine) == {
        "vegetables": 12, "eggs": 30, "dairy": None, "custom-tea": 50,
    }


def test_0005_receipt_alias_schema_upgrades_and_downgrades(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0004")
    with engine.begin() as connection:
        connection.execute(text("INSERT INTO categories (name, slug) VALUES ('Existing', 'existing')"))
    assert "receipt_item_aliases" not in inspect(engine).get_table_names()

    command.upgrade(config, "0005")
    inspector = inspect(engine)
    assert _revision(engine) == "0005"
    assert _schema_diff(
        engine, tables={"receipt_item_aliases", "receipt_alias_names"},
        future_columns={("receipt_item_aliases", "confirmed_label")},
    ) == []
    columns = {column["name"] for column in inspector.get_columns("receipt_item_aliases")}
    assert "family_id" not in columns
    assert "confirmed_label" not in columns  # Introduced in revision 0016.
    assert {tuple(constraint["column_names"]) for constraint in inspector.get_unique_constraints("receipt_item_aliases")} == {
        ("store_key", "raw_name_normalized"),
    }
    alias_fk = inspector.get_foreign_keys("receipt_item_aliases")[0]
    assert (alias_fk["referred_table"], alias_fk["options"]["ondelete"]) == ("categories", "SET NULL")
    name_fk = inspector.get_foreign_keys("receipt_alias_names")[0]
    assert (name_fk["referred_table"], name_fk["options"]["ondelete"]) == ("receipt_item_aliases", "CASCADE")
    assert inspector.get_pk_constraint("receipt_alias_names")["constrained_columns"] == ["alias_id", "confirmed_item_name"]

    command.downgrade(config, "0004")
    assert _revision(engine) == "0004"
    assert {"receipt_alias_names", "receipt_item_aliases"}.isdisjoint(inspect(engine).get_table_names())
    with engine.connect() as connection:
        assert connection.execute(text("SELECT name FROM categories WHERE slug = 'existing'")).scalar_one() == "Existing"


# ─── 0006 (status constraints) ───────────────────────────────────


def _seed_status_rows(engine):
    with engine.begin() as connection:
        connection.execute(text("INSERT INTO categories (id, name, slug) VALUES (1, 'Food', 'food')"))
        connection.execute(text(
            "INSERT INTO items (id, name, category_id, owner, purchase_date, quantity_value, "
            "quantity_unit, location, unopened_expiration_date, current_expiration_date, status) "
            "VALUES (1, 'Tomato', 1, 'Alex', '2026-11-24', 2, 'pcs', 'Fridge', "
            "'infinite', 'infinite', 'active')"
        ))
        connection.execute(text(
            "INSERT INTO restock_items (id, name, category_id, source_item_id, status) VALUES "
            "(1, 'Tomato', 1, 1, 'pending'), (2, 'Milk', NULL, NULL, 'done')"
        ))


def _status_constraint_names(engine, table):
    return {check["name"] for check in inspect(engine).get_check_constraints(table)}


def test_0006_rejects_invalid_rows_before_changing_either_table(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0005")
    _seed_status_rows(engine)
    with engine.begin() as connection:
        connection.execute(text("UPDATE items SET status = 'Active'"))
        connection.execute(text("UPDATE restock_items SET status = 'banana'"))

    with pytest.raises(RuntimeError, match=r"invalid status rows \(items: 1, restock_items: 2\)"):
        command.upgrade(config, "0006")

    assert _revision(engine) == "0005"
    assert "ck_items_status" not in _status_constraint_names(engine, "items")
    assert "ck_restock_items_status" not in _status_constraint_names(engine, "restock_items")
    with engine.connect() as connection:
        assert connection.execute(text("SELECT status FROM items")).scalars().all() == ["Active"]
        assert connection.execute(text("SELECT status FROM restock_items")).scalars().all() == [
            "banana", "banana",
        ]


def test_0006_status_checks_upgrade_and_downgrade_preserve_rows(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0005")
    _seed_status_rows(engine)

    command.upgrade(config, "0006")
    assert _revision(engine) == "0006"
    for table, valid_values in (
        ("items", ("active", "expiring soon", "expired", "consumed")),
        ("restock_items", ("pending", "done")),
    ):
        assert f"ck_{table}_status" in _status_constraint_names(engine, table)
        update = text(f"UPDATE {table} SET status = :status WHERE id = 1")
        with engine.begin() as connection:
            for status in reversed(valid_values):
                connection.execute(update, {"status": status})
        for status in ("banana", valid_values[0].upper(), f"{valid_values[0]} "):
            with _rejected(), engine.begin() as connection:
                connection.execute(update, {"status": status})

    with engine.connect() as connection:
        assert connection.execute(text("SELECT status, category_id FROM items")).one() == (
            "active", 1,
        )
        assert connection.execute(text(
            "SELECT status, category_id, source_item_id FROM restock_items ORDER BY id"
        )).all() == [("pending", 1, 1), ("done", None, None)]

    command.downgrade(config, "0005")
    assert _revision(engine) == "0005"
    with engine.begin() as connection:
        for table in ("items", "restock_items"):
            assert f"ck_{table}_status" not in _status_constraint_names(engine, table)
            connection.execute(text(f"UPDATE {table} SET status = 'legacy' WHERE id = 1"))
            assert connection.execute(text(
                f"SELECT status, category_id FROM {table} WHERE id = 1"
            )).one() == ("legacy", 1)
        assert connection.execute(text(
            "SELECT source_item_id FROM restock_items WHERE id = 1"
        )).scalar_one() == 1


def test_0007_upgrade_and_downgrade_preserve_status_checks_and_rows(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0006")
    _seed_status_rows(engine)
    with engine.begin() as connection:
        connection.execute(text("UPDATE items SET quantity_value = 1.23456 WHERE id = 1"))
        connection.execute(text(
            "UPDATE restock_items SET quantity_value = 2.34567, "
            "created_at = '2026-11-20 10:00:00' WHERE id = 1"
        ))
        connection.execute(text(
            "INSERT INTO recipes (id, source_type, source_name, title, is_user_created) "
            "VALUES (1, 'user', 'User', 'Soup', 1)"
        ))
        connection.execute(text(
            "INSERT INTO recipe_favorites (id, recipe_id, note) VALUES "
            "(1, 1, 'First'), (2, 1, 'Duplicate')"
        ))

    command.upgrade(config, "0007")

    for revision in ("0007", "0006"):
        assert _revision(engine) == revision
        inspector = inspect(engine)
        for table, index, column in (
            ("items", "ix_items_status", "status"),
            ("restock_items", "ix_restock_items_status", "status"),
            ("recipes", "ix_recipes_source_type", "source_type"),
        ):
            indexes = _named_indexes(inspector, table)
            assert indexes == ({index: [column]} if revision == "0007" else {})
        for table in ("items", "restock_items"):
            assert f"ck_{table}_status" in _status_constraint_names(engine, table)
            quantity_type = next(
                column["type"] for column in inspector.get_columns(table)
                if column["name"] == "quantity_value"
            )
            if revision == "0007":
                assert isinstance(quantity_type, Numeric)
                assert (quantity_type.precision, quantity_type.scale) == (12, 3)
            else:
                assert isinstance(quantity_type, Float)
            with _rejected(), engine.begin() as connection:
                connection.execute(text(f"UPDATE {table} SET status = 'banana' WHERE id = 1"))

        favorite_keys = inspector.get_unique_constraints("recipe_favorites")
        restock_columns = {col["name"]: col for col in inspector.get_columns("restock_items")}
        with engine.connect() as connection:
            # MySQL returns DECIMAL as Decimal and FLOAT as float; compare numbers.
            assert _numbers(connection.execute(text(
                "SELECT quantity_value, status FROM items WHERE id = 1"
            )).one()) == (1.235, "active")
            assert [_numbers(row) for row in connection.execute(text(
                "SELECT quantity_value, status, source_item_id FROM restock_items ORDER BY id"
            ))] == [(2.346, "pending", 1), (None, "done", None)]
            assert connection.execute(text(
                "SELECT id, note FROM recipe_favorites"
            )).all() == [(1, "First")]
            if revision == "0007":
                assert restock_columns["updated_at"]["nullable"] is False
                assert connection.execute(text(
                    "SELECT updated_at = created_at FROM restock_items WHERE id = 1"
                )).scalar_one()
                assert {key["name"]: key["column_names"] for key in favorite_keys} == {
                    "uq_recipe_favorites_recipe_id": ["recipe_id"],
                }
            else:
                assert "updated_at" not in restock_columns
                assert favorite_keys == []

        if revision == "0007":
            with _rejected(), engine.begin() as connection:
                connection.execute(text("INSERT INTO recipe_favorites (recipe_id) VALUES (1)"))
            command.downgrade(config, "0006")

    with engine.begin() as connection:
        connection.execute(text("INSERT INTO recipe_favorites (recipe_id) VALUES (1)"))
        assert connection.execute(text("SELECT COUNT(*) FROM recipe_favorites")).scalar_one() == 2


def test_0008_adds_and_removes_shopping_checked_at_and_keeps_rows(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0007")
    _seed_status_rows(engine)
    with engine.connect() as connection:
        before = connection.execute(text(
            "SELECT id, name, status, quantity_value FROM restock_items ORDER BY id"
        )).all()

    command.upgrade(config, "0008")
    command.upgrade(config, "0008")  # already applied: no-op
    columns = {col["name"]: col for col in inspect(engine).get_columns("restock_items")}
    assert columns["shopping_checked_at"]["nullable"] is True
    with engine.begin() as connection:
        assert connection.execute(text(
            "SELECT COUNT(*) FROM restock_items WHERE shopping_checked_at IS NOT NULL"
        )).scalar_one() == 0
        connection.execute(text(
            "UPDATE restock_items SET shopping_checked_at = '2026-11-25 10:00:00' WHERE id = 1"
        ))

    command.downgrade(config, "0007")
    assert _revision(engine) == "0007"
    assert "shopping_checked_at" not in {col["name"] for col in inspect(engine).get_columns("restock_items")}
    assert "ck_restock_items_status" in _status_constraint_names(engine, "restock_items")
    with _rejected(), engine.begin() as connection:
        connection.execute(text("UPDATE restock_items SET status = 'banana' WHERE id = 1"))
    with engine.connect() as connection:
        assert connection.execute(text(
            "SELECT id, name, status, quantity_value FROM restock_items ORDER BY id"
        )).all() == before


def test_0009_recipe_photos_upgrade_constraints_and_downgrade(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0008")
    with engine.begin() as conn:
        conn.execute(sa.text(
            "INSERT INTO recipes (id, title, source_type, source_name, is_user_created) "
            "VALUES (1, 'Dinner', 'user', 'User', 1)"
        ))
        conn.execute(sa.text(
            "INSERT INTO recipe_usage_history (id, recipe_id, event_type) VALUES (1, 1, 'cooked')"
        ))

    command.upgrade(config, "0009")
    command.upgrade(config, "0009")
    # Earlier metadata reads used a pooled connection from before the DDL.
    engine.dispose()
    inspector = sa.inspect(engine)
    table = "recipe_photos"
    assert set(_named_indexes(inspector, table)) == {
        "ix_recipe_photos_recipe_id", "ix_recipe_photos_usage_history_id",
    }
    assert {c["name"] for c in inspector.get_check_constraints(table)} == {
        "ck_recipe_photos_origin", "ck_recipe_photos_group", "ck_recipe_photos_source_group",
    }
    assert {c["name"] for c in inspector.get_unique_constraints(table)} == {
        "uq_recipe_photos_source_path",
    }
    assert {f["referred_table"] for f in inspector.get_foreign_keys(table)} == {
        "recipes", "recipe_usage_history",
    }

    stmt = sa.text(
        "INSERT INTO recipe_photos (recipe_id, origin, step_number, usage_history_id, "
        "position, sha256, width, height, bytes, source_path) "
        "VALUES (1, :origin, :step, :history, 0, 'hash', 1, 1, 1, :path)"
    )
    with engine.begin() as conn:
        conn.execute(stmt, dict(origin="howtocook", step=None, history=None, path="example.jpg"))
        for _ in range(2):
            conn.execute(stmt, dict(origin="user", step=None, history=None, path=None))
        for invalid in [
            dict(origin="user", step=10, history=1, path=None),
            dict(origin="howtocook", step=None, history=1, path=None),
            dict(origin="USER", step=None, history=None, path=None),
            dict(origin="howtocook", step=None, history=None, path="example.jpg"),
        ]:
            with _rejected(), conn.begin_nested():
                conn.execute(stmt, invalid)

    command.downgrade(config, "0008")
    assert not sa.inspect(engine).has_table(table)
    with engine.connect() as conn:
        assert conn.execute(sa.text("SELECT id, title FROM recipes")).all() == [(1, "Dinner")]


def test_0010_kitchen_equipment_upgrade_constraints_and_downgrade(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0009")
    recipe_select = text("SELECT id, title, cook_time_minutes FROM recipes ORDER BY id")
    with engine.begin() as conn:
        conn.execute(text(
            "INSERT INTO recipes (id, title, source_type, source_name, is_user_created, cook_time_minutes) "
            "VALUES (1, 'Dinner', 'user', 'User', 1, 30)"
        ))
        before = [_numbers(row) for row in conn.execute(recipe_select)]
    assert not inspect(engine).has_table("household_equipment")
    assert not inspect(engine).has_table("recipe_equipment")

    command.upgrade(config, "0010")
    command.upgrade(config, "0010")
    engine.dispose()
    inspector = inspect(engine)
    assert inspector.get_pk_constraint("household_equipment")["constrained_columns"] == ["code"]
    assert _named_indexes(inspector, "household_equipment") == {}
    assert _named_indexes(inspector, "recipe_equipment") == {
        "ix_recipe_equipment_recipe_id": ["recipe_id"],
    }
    assert {
        constraint["name"]: constraint["column_names"]
        for constraint in inspector.get_unique_constraints("recipe_equipment")
    } == {"uq_recipe_equipment_group_code": ["recipe_id", "group_index", "equipment_code"]}
    assert {
        (tuple(fk["constrained_columns"]), fk["referred_table"], tuple(fk["referred_columns"]))
        for fk in inspector.get_foreign_keys("recipe_equipment")
    } == {(("recipe_id",), "recipes", ("id",))}

    insert_option = text(
        "INSERT INTO recipe_equipment (recipe_id, group_index, equipment_code) VALUES (1, :idx, :code)"
    )
    with engine.begin() as conn:
        conn.execute(text("INSERT INTO household_equipment (code) VALUES ('oven')"))
        assert conn.execute(text("SELECT created_at FROM household_equipment")).scalar_one() is not None
        conn.execute(insert_option, dict(idx=0, code="oven"))
        conn.execute(insert_option, dict(idx=0, code="rice_cooker"))
        conn.execute(insert_option, dict(idx=1, code="oven"))
        with _rejected(), conn.begin_nested():
            conn.execute(insert_option, dict(idx=0, code="oven"))

    command.downgrade(config, "0009")
    assert not inspect(engine).has_table("recipe_equipment")
    assert not inspect(engine).has_table("household_equipment")
    with engine.connect() as conn:
        assert [_numbers(row) for row in conn.execute(recipe_select)] == before


def test_0012_owner_migration_preserves_stock_and_source_links(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0011")
    _seed_status_rows(engine)
    command.upgrade(config, "0012")

    foreign_key = next(
        fk for fk in inspect(engine).get_foreign_keys("items")
        if fk["constrained_columns"] == ["owner_member_id"]
    )
    assert foreign_key["referred_table"] == "household_members"
    assert foreign_key["options"]["ondelete"] == "SET NULL"
    with engine.connect() as connection:
        assert connection.execute(text(
            "SELECT owner, owner_member_id FROM items WHERE id = 1"
        )).one() == ("Alex", None)
    command.downgrade(config, "0011")
    with engine.connect() as connection:
        assert connection.execute(text("SELECT source_item_id FROM restock_items WHERE id = 1")).scalar() == 1


def test_0016_product_labels_are_nullable_and_preserve_existing_stock(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0015")
    _seed_status_rows(engine)

    command.upgrade(config, "0016")
    columns = {"items": "label", "restock_items": "label", "receipt_item_aliases": "confirmed_label"}
    inspector = inspect(engine)
    for table, name in columns.items():
        column = next(column for column in inspector.get_columns(table) if column["name"] == name)
        assert column["nullable"]
        assert column["type"].length == 100
    with engine.connect() as connection:
        assert connection.execute(text("SELECT name, label FROM items WHERE id = 1")).one() == ("Tomato", None)
        assert connection.execute(text("SELECT label FROM restock_items WHERE id = 1")).scalar_one() is None
    command.downgrade(config, "0015")
    for table, name in columns.items():
        assert name not in {column["name"] for column in inspect(engine).get_columns(table)}


def test_0019_ai_job_constraints_and_downgrade(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0018")
    assert not inspect(engine).has_table("ai_jobs")
    command.upgrade(config, "0019")
    table = sa.Table("ai_jobs", sa.MetaData(), autoload_with=engine)
    assert _named_indexes(inspect(engine), "ai_jobs") == {
        "ix_ai_jobs_created_at": ["created_at"], "ix_ai_jobs_expires_at": ["expires_at"],
    }
    with engine.begin() as connection:
        connection.execute(table.insert().values(id="valid", kind="intake_parse", status="queued", request={}))
    for kind, status in [("recipe_parse", "queued"), ("INTAKE_PARSE", "queued"), ("intake_parse", "unknown")]:
        with _rejected(), engine.begin() as connection:
            connection.execute(table.insert().values(id="invalid", kind=kind, status=status, request={}))
    command.downgrade(config, "0018")
    assert not inspect(engine).has_table("ai_jobs")


def test_0020_extends_job_kind_and_downgrade_only_removes_recipe_jobs(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0019")
    table = sa.Table("ai_jobs", sa.MetaData(), autoload_with=engine)
    with engine.begin() as connection:
        connection.execute(table.insert().values(id="intake", status="queued", kind="intake_parse", request={}))
    command.upgrade(config, "0020")
    with engine.begin() as connection:
        connection.execute(table.insert().values(id="recipe", status="queued", kind="recipe_parse", request={}))
        assert list(connection.scalars(sa.select(table.c.id).order_by(table.c.id))) == ["intake", "recipe"]
    for kind in ("RECIPE_PARSE", "unknown"):
        with _rejected(), engine.begin() as connection:
            connection.execute(table.insert().values(id="invalid", status="queued", kind=kind, request={}))
    command.downgrade(config, "0019")
    with engine.begin() as connection:
        assert list(connection.scalars(sa.select(table.c.id))) == ["intake"]
    with _rejected(), engine.begin() as connection:
        connection.execute(table.insert().values(id="recipe", status="queued", kind="recipe_parse", request={}))


def test_0021_adds_dining_tables_and_preserves_other_jobs_on_downgrade(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0020")
    jobs = sa.Table("ai_jobs", sa.MetaData(), autoload_with=engine)
    with engine.begin() as connection:
        for kind in ("intake_parse", "recipe_parse"):
            connection.execute(jobs.insert().values(id=kind, kind=kind, status="queued", request={}))
    with _rejected(), engine.begin() as connection:
        connection.execute(jobs.insert().values(id="guess", kind="recipe_guess", status="queued", request={}))

    command.upgrade(config, "0021")
    if IS_SQLITE:
        # Alembic uses a separate connection. Reopen pooled SQLite connections
        # before reflecting tables added since their last PRAGMA query.
        engine.dispose()
    inspector = inspect(engine)
    assert {fk["referred_table"]: fk["options"]["ondelete"] for fk in inspector.get_foreign_keys("dining_notes")} == {
        "recipes": "SET NULL", "household_members": "SET NULL",
    }
    assert inspector.get_foreign_keys("dining_note_photos")[0]["options"]["ondelete"] == "CASCADE"
    with engine.begin() as connection:
        connection.execute(jobs.insert().values(id="guess", kind="recipe_guess", status="queued", request={}))
    assert _schema_diff(
        engine, APP_TABLES - {"accounts", "account_sessions", "email_codes", "spaces", "space_invites"},
        before_spaces=True,
    ) == []
    command.downgrade(config, "0020")
    if IS_SQLITE:
        engine.dispose()
    assert not {"dining_notes", "dining_note_photos"} & set(inspect(engine).get_table_names())
    with engine.connect() as connection:
        assert set(connection.scalars(sa.select(jobs.c.kind))) == {"intake_parse", "recipe_parse"}
    with _rejected(), engine.begin() as connection:
        connection.execute(jobs.insert().values(id="guess", kind="recipe_guess", status="queued", request={}))


def test_0022_adds_accounts_and_sessions_and_preserves_business_data(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0021")
    before = set(inspect(engine).get_table_names())
    with engine.begin() as connection:
        connection.execute(old_scope_tables()["settings"].insert().values(
            key="test_0022", value="preserve me", updated_at=sa.func.now(),
        ))

    command.upgrade(config, "0022")
    engine.dispose()
    inspector = inspect(engine)
    assert set(inspector.get_table_names()) == before | {"accounts", "account_sessions"}
    assert _schema_diff(
        engine, {"accounts", "account_sessions"}, future_columns={("accounts", "email_verified_at")},
    ) == []
    foreign_key, = inspector.get_foreign_keys("account_sessions")
    assert foreign_key["referred_table"] == "accounts"
    assert foreign_key["options"]["ondelete"] == "CASCADE"
    for table, column in (("accounts", "email"), ("account_sessions", "token_hash")):
        assert [column] in [entry["column_names"] for entry in inspector.get_unique_constraints(table)]

    command.downgrade(config, "0021")
    engine.dispose()
    assert set(inspect(engine).get_table_names()) == before
    with engine.connect() as connection:
        query = sa.select(Base.metadata.tables["settings"].c.value).filter_by(key="test_0022")
        assert connection.scalar(query) == "preserve me"


def test_0023_upgrade_and_downgrade_preserve_accounts_and_device_sessions(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0022")
    accounts = sa.Table("accounts", sa.MetaData(), autoload_with=engine)
    sessions = sa.Table("account_sessions", sa.MetaData(), autoload_with=engine)
    with engine.begin() as connection:
        account_id, = connection.execute(accounts.insert().values(
            email="migration@example.test", display_name="Migration", ui_locale="en",
            client_salt="test-salt", client_iterations=600_000, auth_hash="test-hash",
        )).inserted_primary_key
        connection.execute(sessions.insert().values(
            account_id=account_id, token_hash="test-digest", device_name="Test device", last_used_at=sa.func.now(),
        ))

    command.upgrade(config, "0023")
    engine.dispose()
    assert _schema_diff(engine, (APP_TABLES - {"spaces", "space_invites", "deleted_subjects"}) | {"email_codes"}, before_spaces=True) == []
    email_codes = sa.Table("email_codes", sa.MetaData(), autoload_with=engine)
    inspector = inspect(engine)
    assert inspector.get_foreign_keys("email_codes")[0]["options"]["ondelete"] == "CASCADE"
    with engine.begin() as connection:
        account_table = sa.Table("accounts", sa.MetaData(), autoload_with=connection)
        assert connection.scalar(sa.select(account_table.c.email_verified_at)) is None
        connection.execute(account_table.update().values(email_verified_at=sa.func.now()))
        connection.execute(email_codes.insert().values(
            id="test-code-id", purpose="reset", email="migration@example.test", account_id=account_id,
            code_hash="test-code-hash", expires_at=sa.func.now(),
        ))
        assert connection.scalar(sa.select(email_codes.c.attempts)) == 0

    command.downgrade(config, "0022")
    engine.dispose()
    assert not inspect(engine).has_table("email_codes")
    assert {column["name"] for column in inspect(engine).get_columns("accounts")} == set(accounts.c.keys())
    with engine.connect() as connection:
        assert connection.scalar(sa.select(accounts.c.id)) == account_id
        assert connection.scalar(sa.select(sessions.c.token_hash)) == "test-digest"


def test_0024_preserves_legacy_members_and_backfills_personal_spaces(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0023")
    old_members = sa.Table("household_members", sa.MetaData(), autoload_with=engine)
    old_accounts = sa.Table("accounts", sa.MetaData(), autoload_with=engine)
    display_name = "An existing account with a display name longer than thirty characters"
    with engine.begin() as connection:
        legacy_member_id, = connection.execute(old_members.insert().values(
            name="Existing member", color="#FF00FF", position=3,
        )).inserted_primary_key
        account_id, = connection.execute(old_accounts.insert().values(
            email="migration@example.test", display_name=display_name, ui_locale="en",
            client_salt="test-salt", client_iterations=600_000, auth_hash="test-hash",
        )).inserted_primary_key

    command.upgrade(config, "0024")
    engine.dispose()
    assert _schema_diff(engine) == []
    spaces = Base.metadata.tables["spaces"]
    members = Base.metadata.tables["household_members"]
    with engine.begin() as connection:
        legacy = connection.execute(sa.select(spaces).where(spaces.c.legacy.is_(True))).one()
        assert (legacy.name, legacy.kind, legacy.created_by_account_id, legacy.remover_account_id) == (
            "我家", "shared", None, None,
        )
        preserved = connection.execute(sa.select(members).where(members.c.id == legacy_member_id)).one()
        assert (preserved.space_id, preserved.name, preserved.position, preserved.account_id) == (
            legacy.id, "Existing member", 3, None,
        )
        personal = connection.execute(sa.select(spaces).where(spaces.c.created_by_account_id == account_id)).one()
        assert (personal.kind, personal.name, personal.legacy) == ("personal", display_name, None)
        member = connection.execute(sa.select(members).where(members.c.account_id == account_id)).one()
        assert member.joined_at is not None
        assert (member.space_id, member.name, member.color) == (personal.id, display_name, "#007AFF")

    for value in (True, False):
        with _rejected(), engine.begin() as connection:
            connection.execute(spaces.insert().values(kind="shared", name="Invalid legacy flag", legacy=value))

    command.downgrade(config, "0023")
    engine.dispose()
    assert not inspect(engine).has_table("spaces")
    with engine.connect() as connection:
        assert connection.execute(sa.select(old_members.c.id, old_members.c.name)).all() == [
            (legacy_member_id, "Existing member"),
        ]


def test_0025_moves_legacy_data_hidden_photos_and_manual_covers_and_round_trips(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0024")
    old = sa.MetaData()
    old.reflect(engine, only=("spaces", "settings", "recipes", "recipe_photos"))
    spaces, settings, recipes, photos = (old.tables[name] for name in ("spaces", "settings", "recipes", "recipe_photos"))
    with engine.begin() as connection:
        legacy = connection.scalar(sa.select(spaces.c.id).where(spaces.c.legacy.is_(True)))
        connection.execute(settings.insert().values(key="default_locale", value="en"))
        original, = connection.execute(recipes.insert().values(
            source_type="howtocook", source_name="HowToCook", title="Built-in", is_user_created=False,
        )).inserted_primary_key
        fork, = connection.execute(recipes.insert().values(
            source_type="user", source_name="User", title="Fork", is_user_created=True, base_recipe_id=original,
        )).inserted_primary_key
        photo_values = {"origin": "howtocook", "position": 0, "sha256": "a" * 64, "width": 8, "height": 8, "bytes": 60}
        cover, = connection.execute(photos.insert().values(
            **photo_values, recipe_id=original, is_cover=True,
        )).inserted_primary_key
        hidden, = connection.execute(photos.insert().values(
            **photo_values, recipe_id=original, hidden=True,
        )).inserted_primary_key
        copied, = connection.execute(photos.insert().values(
            **photo_values, recipe_id=fork, is_cover=True,
        )).inserted_primary_key

    command.upgrade(config, "0025")
    engine.dispose()
    assert _schema_diff(engine) == []
    metadata = Base.metadata.tables
    with engine.connect() as connection:
        recipe_rows = metadata["recipes"]
        photo_rows = metadata["recipe_photos"]
        assert dict(connection.execute(sa.select(recipe_rows.c.id, recipe_rows.c.space_id)).all()) == {
            original: None, fork: legacy,
        }
        assert dict(connection.execute(sa.select(photo_rows.c.id, photo_rows.c.space_id)).all()) == {
            cover: None, hidden: None, copied: legacy,
        }
        assert set(connection.execute(sa.select(metadata["recipe_cover_choices"]))) == {
            (legacy, original, cover), (legacy, fork, copied),
        }
        assert set(connection.execute(sa.select(metadata["recipe_photo_hidden"]))) == {(legacy, hidden)}
        assert connection.scalar(sa.select(metadata["settings"].c.space_id)) == legacy

    command.downgrade(config, "0024")
    engine.dispose()
    with engine.connect() as connection:
        assert connection.scalar(sa.select(settings.c.value)) == "en"
        assert set(connection.scalars(sa.select(photos.c.id).where(photos.c.is_cover.is_(True)))) == {cover, copied}
        assert set(connection.scalars(sa.select(photos.c.id).where(photos.c.hidden.is_(True)))) == {hidden}
    assert _schema_diff(engine) == []


def test_0025_rejects_multi_space_downgrade(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0025")
    engine.dispose()
    with engine.begin() as connection:
        connection.execute(Base.metadata.tables["spaces"].insert().values(kind="shared", name="Another"))
    with pytest.raises(RuntimeError, match="requires a single space"):
        command.downgrade(config, "0024")
    assert _revision(engine) == "0025"


def test_0025_backfills_live_space_events_and_removes_deleted_space_events(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0024")
    spaces = Base.metadata.tables["spaces"]
    old_activity = sa.Table("activity_log", sa.MetaData(), autoload_with=engine)
    with engine.begin() as connection:
        live_id, = connection.execute(spaces.insert().values(kind="shared", name="Live")).inserted_primary_key
        deleted_id, = connection.execute(spaces.insert().values(kind="shared", name="Deleted")).inserted_primary_key
        connection.execute(spaces.delete().where(spaces.c.id == deleted_id))
        connection.execute(old_activity.insert(), [
            {
                "operation_id": f"test-{action}", "source": "app", "action": action,
                "entity_type": entity_type, "entity_id": str(entity_id), "changes": {},
            }
            for action, entity_type, entity_id in (
                ("space.create", "space", live_id),
                ("space.leave", "space", deleted_id),
                ("account.create", "account", live_id),
            )
        ])

    command.upgrade(config, "0025")
    engine.dispose()
    activity = Base.metadata.tables["activity_log"]
    with engine.connect() as connection:
        events = dict(connection.execute(sa.select(activity.c.action, activity.c.space_id)).all())

    assert events == {"space.create": live_id, "account.create": None}


def test_0025_mysql_offline_backfill_casts_space_event_id_to_integer():
    config = _alembic("mysql+pymysql://")
    output = StringIO()
    config.output_buffer = output

    command.upgrade(config, "0024:0025", sql=True)

    assert "spaces.id = CAST(activity_log.entity_id AS SIGNED INTEGER)" in output.getvalue()


def test_0026_accepts_moved_stock_and_keeps_purchase_on_downgrade(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0025")
    spaces, categories = (Base.metadata.tables[name] for name in ("spaces", "categories"))
    items = sa.Table("items", sa.MetaData(), autoload_with=engine)
    with engine.begin() as connection:
        space = connection.scalar(sa.select(spaces.c.id).where(spaces.c.legacy.is_(True)))
        category, = connection.execute(categories.insert().values(
            space_id=space, slug="test-moves", name="Test moves", recipe_usage="never",
        )).inserted_primary_key
        item_id, = connection.execute(items.insert().values(
            space_id=space, category_id=category, name="Moved purchase", owner="", quantity_value=0,
            quantity_unit="pcs", location="Pantry", purchase_date="2026-01-01",
            unopened_expiration_date="infinite", current_expiration_date="infinite", status="consumed",
        )).inserted_primary_key
    with engine.begin() as connection, _rejected():
        connection.execute(items.update().where(items.c.id == item_id).values(status="moved"))

    command.upgrade(config, "0026")
    with engine.begin() as connection:
        connection.execute(items.update().where(items.c.id == item_id).values(status="moved"))
        assert connection.scalar(sa.select(items.c.status).where(items.c.id == item_id)) == "moved"
    with engine.begin() as connection, _rejected():
        connection.execute(items.update().where(items.c.id == item_id).values(status="MOVED"))

    command.downgrade(config, "0025")
    with engine.connect() as connection:
        row = connection.execute(sa.select(items.c.status, items.c.purchase_date).where(items.c.id == item_id)).one()
        assert row == ("consumed", "2026-01-01")


def test_0027_adds_trash_metadata_and_round_trips_existing_rows(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0026")
    spaces, categories = (Base.metadata.tables[name] for name in ("spaces", "categories"))
    items = sa.Table("items", sa.MetaData(), autoload_with=engine)
    with engine.begin() as connection:
        space_id = connection.scalar(sa.select(spaces.c.id).where(spaces.c.legacy.is_(True)))
        category_id, = connection.execute(categories.insert().values(
            space_id=space_id, slug="trash-test", name="Trash migration test", recipe_usage="never",
        )).inserted_primary_key
        item_id, = connection.execute(items.insert().values(
            space_id=space_id, category_id=category_id, name="Stock before migration", owner="",
            quantity_value=2, quantity_unit="pcs", location="Pantry", purchase_date="2026-01-01",
            unopened_expiration_date="infinite", current_expiration_date="infinite", status="active",
        )).inserted_primary_key

    command.upgrade(config, "0027")
    items = sa.Table("items", sa.MetaData(), autoload_with=engine)
    assert _schema_diff(engine) == []
    inspector = inspect(engine)
    kinds = ("items", "restock_items", "recipes", "meals", "dining_notes")
    for kind in kinds:
        assert _named_indexes(inspector, kind)[f"ix_{kind}_deleted_at"] == ["deleted_at"]
        fk = next(fk for fk in inspector.get_foreign_keys(kind) if fk["constrained_columns"] == ["deleted_by_member_id"])
        assert fk["referred_table"] == "household_members" and fk["options"]["ondelete"] == "SET NULL"
    assert "deleted_at" not in {column["name"] for column in inspector.get_columns("meal_wishes")}
    with engine.begin() as connection:
        row = connection.execute(sa.select(
            items.c.name, items.c.deleted_at, items.c.deleted_by_member_id,
        ).where(items.c.id == item_id)).one()
        assert row == ("Stock before migration", None, None)
        connection.execute(items.update().where(items.c.id == item_id).values(deleted_at=sa.func.now()))

    with pytest.raises(RuntimeError, match=r"empty trash \(items: 1, restock_items: 0, recipes: 0, meals: 0, dining_notes: 0\)"):
        command.downgrade(config, "0026")
    assert _revision(engine) == "0027"
    assert _schema_diff(engine) == []
    with engine.begin() as connection:
        assert connection.scalar(sa.select(items.c.deleted_at).where(items.c.id == item_id)) is not None
        connection.execute(items.update().where(items.c.id == item_id).values(deleted_at=None))

    command.downgrade(config, "0026")
    assert _schema_diff(engine) == []
    with engine.connect() as connection:
        assert connection.scalar(sa.select(items.c.name).where(items.c.id == item_id)) == "Stock before migration"


def test_0027_mysql_offline_uses_one_alter_per_table():
    sql = StringIO()
    config = _alembic("mysql+pymysql://unused/unused")
    config.output_buffer = sql
    command.upgrade(config, "0026:0027", sql=True)
    statements = sql.getvalue().splitlines()
    alters = [line for line in statements if line.startswith("ALTER TABLE")]
    assert len(alters) == 5
    assert all("ADD COLUMN deleted_at" in line and "ON DELETE SET NULL" in line for line in alters)
    assert "meal_wishes" not in sql.getvalue()


def test_0028_mysql_offline_adds_fractional_recipe_timestamp():
    sql = StringIO()
    config = _alembic("mysql+pymysql://unused/unused")
    config.output_buffer = sql
    command.upgrade(config, "0027:0028", sql=True)
    assert "ALTER TABLE recipes CHANGE updated_at updated_at DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6)" in sql.getvalue()


def test_0029_ingredient_concepts_round_trip(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0028")
    metadata = sa.MetaData()
    metadata.reflect(engine, only=("recipes", "recipe_ingredients"))
    recipes, ingredients = metadata.tables["recipes"], metadata.tables["recipe_ingredients"]
    with engine.begin() as connection:
        recipe_id, = connection.execute(recipes.insert().values(
            title="Before lexicon", source_type="howtocook", source_name="HowToCook", is_user_created=False,
        )).inserted_primary_key
        connection.execute(ingredients.insert().values(
            recipe_id=recipe_id, ingredient_name="鸡蛋", is_optional=False, is_seasoning=False, sort_order=0,
        ))

    command.upgrade(config, "0029")
    assert _schema_diff(engine) == []
    current = Base.metadata.tables["recipe_ingredients"]
    with engine.connect() as connection:
        row = connection.execute(sa.select(current)).one()
        assert (row.ingredient_name, row.concept_id, row.form_id, row.lexicon_version) == ("鸡蛋", None, None, None)
    command.downgrade(config, "0028")
    assert _schema_diff(engine) == []
    with engine.connect() as connection:
        assert connection.scalar(sa.select(ingredients.c.ingredient_name)) == "鸡蛋"


def test_0029_mysql_offline_adds_nullable_ingredient_fields_and_index():
    output = StringIO()
    config = _alembic("mysql+pymysql://unused:unused@localhost/unused")
    config.output_buffer = output
    command.upgrade(config, "0028:0029", sql=True)
    sql = output.getvalue()
    assert "ADD COLUMN concept_id VARCHAR(64)" in sql
    assert "CREATE INDEX ix_recipe_ingredients_concept_id" in sql


def test_0030_backfills_recipe_hash_and_cascades_translations(fresh_db):
    from hashlib import sha256

    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0029")
    before = sa.Table("recipes", sa.MetaData(), autoload_with=engine)
    raw = "# 样例\r\n"
    with engine.begin() as connection:
        recipe_id, = connection.execute(before.insert().values(
            title="样例", source_type="howtocook", source_name="HowToCook", is_user_created=False,
            raw_markdown=raw,
        )).inserted_primary_key
    command.upgrade(config, "0030")
    assert _schema_diff(engine) == []
    recipe = Base.metadata.tables["recipes"]
    translations = Base.metadata.tables["recipe_translations"]
    with engine.begin() as connection:
        if engine.dialect.name == "sqlite":
            connection.exec_driver_sql("PRAGMA foreign_keys=ON")
        fingerprint = connection.scalar(sa.select(recipe.c.source_sha256).where(recipe.c.id == recipe_id))
        assert fingerprint == sha256(raw.encode()).hexdigest()
        connection.execute(translations.insert().values(
            recipe_id=recipe_id, locale="en", title="Sample", steps=[], ingredients=[],
            source_sha256=fingerprint, translator="human", reviewed=False, lexicon_version=1,
        ))
        connection.execute(recipe.delete().where(recipe.c.id == recipe_id))
        assert connection.scalar(sa.select(sa.func.count()).select_from(translations)) == 0
    command.downgrade(config, "0029")
    assert _schema_diff(engine) == []


def test_0030_mysql_offline_supports_native_json_and_cascade():
    sql = StringIO()
    config = _alembic("mysql+pymysql://unused/unused")
    config.output_buffer = sql
    command.upgrade(config, "0029:0030", sql=True)
    result = sql.getvalue()
    assert "CREATE TABLE recipe_translations" in result
    assert "steps JSON NOT NULL" in result
    assert "PRIMARY KEY (recipe_id, locale)" in result
    assert "REFERENCES recipes (id) ON DELETE CASCADE" in result


def test_0031_adds_nullable_restock_unit_source_and_preserves_existing_rows(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0030")
    restock = sa.Table("restock_items", sa.MetaData(), autoload_with=engine)
    spaces = Base.metadata.tables["spaces"]
    with engine.begin() as connection:
        space_id = connection.scalar(sa.select(spaces.c.id).where(spaces.c.legacy.is_(True)))
        item_id, = connection.execute(restock.insert().values(
            name="Original item", space_id=space_id, status="pending",
        )).inserted_primary_key

    command.upgrade(config, "0031")
    assert _schema_diff(engine) == []
    column, = [column for column in inspect(engine).get_columns("restock_items") if column["name"] == "unit_source"]
    assert column["nullable"]
    assert column["type"].length == 16
    current = Base.metadata.tables["restock_items"]
    with engine.begin() as connection:
        row = connection.execute(sa.select(current.c.name, current.c.unit_source).where(current.c.id == item_id)).one()
        assert tuple(row) == ("Original item", None)
        connection.execute(current.update().where(current.c.id == item_id).values(unit_source="localized"))

    command.downgrade(config, "0030")
    assert _schema_diff(engine) == []
    assert "unit_source" not in {column["name"] for column in inspect(engine).get_columns("restock_items")}
    with engine.connect() as connection:
        assert connection.scalar(sa.select(restock.c.name).where(restock.c.id == item_id)) == "Original item"


def test_0032_corrects_only_earlier_package_dates(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0031")
    spaces, categories = (Base.metadata.tables[name] for name in ("spaces", "categories"))
    items = sa.Table("items", sa.MetaData(), autoload_with=engine)
    opened, early, late = "2026-12-19", "2026-12-20", "2026-12-22"
    stamp = datetime(2026, 12, 19, 12, 34, 56)
    cases = [
        ("earlier", early, opened, late, early),
        ("deleted", early, opened, "infinite", early),
        ("consumed", early, opened, late, early),
        ("later", late, opened, early, early),
        ("equal", early, opened, early, early),
        ("no limit", "infinite", opened, "infinite", "infinite"),
        ("only opened", "infinite", opened, late, late),
        ("unopened", early, None, late, early),
        ("no opened expiry", early, opened, None, early),
    ]

    def rows():
        with engine.connect() as connection:
            return [dict(row) for row in connection.execute(sa.select(items).order_by(items.c.id)).mappings()]

    with engine.begin() as connection:
        space_id = connection.scalar(sa.select(spaces.c.id).where(spaces.c.legacy.is_(True)))
        category_id, = connection.execute(categories.insert().values(
            space_id=space_id, slug="expiry", name="Expiry", recipe_usage="never",
        )).inserted_primary_key
        for name, package, start, after, _ in cases:
            connection.execute(items.insert().values(
                space_id=space_id, category_id=category_id, name=name, owner="", location="Pantry",
                quantity_value=0 if name == "consumed" else 2, quantity_unit="pcs", purchase_date=opened,
                unopened_expiration_date=package, opened_date=start, opened_expiration_date=after,
                current_expiration_date=after if start and after else package, updated_at=stamp,
                status="consumed" if name == "consumed" else "active",
                deleted_at=stamp if name == "deleted" else None,
            ))
    original = rows()
    command.upgrade(config, "0032")
    expected = {name: expiry for name, _, _, _, expiry in cases}
    assert rows() == [dict(row, current_expiration_date=expected[row["name"]]) for row in original]
    command.downgrade(config, "0031")
    assert rows() == original


def test_0033_write_receipts(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0032")
    command.upgrade(config, "0033")
    assert sa.inspect(engine).has_table("write_receipts")
    command.downgrade(config, "0032")
    assert not sa.inspect(engine).has_table("write_receipts")


def test_0034_stock_preferences(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0033")
    spaces, categories = (Base.metadata.tables[name] for name in ("spaces", "categories"))
    items = sa.Table("items", sa.MetaData(), autoload_with=engine)
    with engine.begin() as connection:
        space_id = connection.scalar(sa.select(spaces.c.id).where(spaces.c.legacy.is_(True)))
        category_id, = connection.execute(categories.insert().values(
            space_id=space_id, slug="pref", name="Pref", recipe_usage="never",
        )).inserted_primary_key
        connection.execute(items.insert().values(
            space_id=space_id, category_id=category_id, name="A", owner="", location="Pantry",
            quantity_value=2, quantity_unit="pcs", purchase_date="2026-12-20",
            unopened_expiration_date="infinite", current_expiration_date="infinite", status="active",
        ))
        original = connection.execute(sa.select(items)).one()
    command.upgrade(config, "0034")
    with engine.connect() as connection:
        assert connection.execute(text(
            "SELECT daily_usage, low_stock_days, restock_quantity, plan_priority FROM items"
        )).one() == (None, None, None, False)
        assert connection.execute(sa.select(items)).one() == original
    command.downgrade(config, "0033")
    assert {col["name"] for col in sa.inspect(engine).get_columns("items")} == set(items.c.keys())
    with engine.connect() as connection:
        assert connection.execute(sa.select(items)).one() == original


def test_0035_stock_holds(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0034")
    assert not sa.inspect(engine).has_table("stock_holds")
    command.upgrade(config, "0035")
    assert sa.inspect(engine).has_table("stock_holds")
    assert _schema_diff(engine, {"stock_holds"}) == []
    command.downgrade(config, "0034")
    assert not sa.inspect(engine).has_table("stock_holds")


def test_0036_ai_daily_usage(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0035")
    assert not sa.inspect(engine).has_table("ai_daily_usage")
    command.upgrade(config, "0036")
    assert _schema_diff(engine, {"ai_daily_usage"}) == []
    command.downgrade(config, "0035")
    assert not sa.inspect(engine).has_table("ai_daily_usage")

    usage = Base.metadata.tables["ai_daily_usage"]
    usage.create(engine)
    with engine.begin() as connection:
        connection.execute(usage.insert().values(usage_date=datetime(2026, 12, 1).date(),
                                                scope="total", request_count=12))
    command.upgrade(config, "0036")
    assert _schema_diff(engine, {"ai_daily_usage"}) == []
    with engine.connect() as connection:
        assert connection.scalar(sa.select(usage.c.request_count)) == 12


def test_0036_offline_sql(fresh_db):
    url, _ = fresh_db
    config = _alembic(url)
    config.output_buffer = StringIO()
    command.upgrade(config, "0035:0036", sql=True)
    command.downgrade(config, "0036:0035", sql=True)
    sql = config.output_buffer.getvalue().upper()
    assert "CREATE TABLE AI_DAILY_USAGE" in sql
    assert "USAGE_DATE DATE NOT NULL" in sql
    assert "SCOPE VARCHAR(64) NOT NULL" in sql
    assert "REQUEST_COUNT INTEGER NOT NULL" in sql
    assert "PRIMARY KEY (USAGE_DATE, SCOPE)" in sql
    assert "DROP TABLE AI_DAILY_USAGE" in sql


def _business_contents(engine):
    metadata = sa.MetaData()
    metadata.reflect(engine)
    excluded = {"accounts", "account_sessions", "email_codes", "deleted_subjects", "alembic_version"}
    with engine.connect() as connection:
        return {
            name: (
                sorted(repr(tuple(row)) for row in connection.execute(table.select())),
                sorted(
                    (tuple(spec["constrained_columns"]), spec["referred_table"], tuple(spec["referred_columns"]))
                    for spec in inspect(connection).get_foreign_keys(name)
                ),
            )
            for name, table in metadata.tables.items() if name not in excluded
        }


def test_0037_preserves_populated_legacy_business_tables(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0036")
    table = Base.metadata.tables
    with engine.begin() as connection:
        legacy = connection.scalar(sa.select(table["spaces"].c.id).where(table["spaces"].c.legacy.is_(True)))
        connection.execute(table["household_members"].insert(), [
            {"name": f"Member {number}", "color": "#007AFF", "space_id": legacy, "position": number}
            for number in range(3)
        ])
        category_id, = connection.execute(table["categories"].insert().values(
            space_id=legacy, name="Legacy category", slug="legacy-category",
        )).inserted_primary_key
        connection.execute(table["items"].insert().values(
            space_id=legacy, name="Legacy food", quantity_value=2, quantity_unit="piece", location="Pantry",
            category_id=category_id, owner="Member 0", purchase_date="2026-01-01",
            unopened_expiration_date="2027-01-01", current_expiration_date="2027-01-01",
        ))
        connection.execute(table["recipes"].insert().values(
            space_id=legacy, title="Legacy recipe", source_type="user", is_user_created=True,
        ))
        connection.execute(table["activity_log"].insert().values(
            space_id=legacy, entity_type="item", entity_id="1", action="item.create", changes={},
            operation_id="00000000-0000-0000-0000-000000000001", source="app",
        ))
    expected = _business_contents(engine)
    command.upgrade(config, "0037")
    assert _business_contents(engine) == expected
    assert _schema_diff(engine) == []
    command.downgrade(config, "0036")
    assert _business_contents(engine) == expected


@pytest.mark.parametrize("direction", ["upgrade", "downgrade"])
def test_0037_refuses_nonempty_accounts_before_ddl(fresh_db, direction):
    url, engine = fresh_db
    config = _alembic(url)
    source, target = ("0036", "0037") if direction == "upgrade" else ("0037", "0036")
    command.upgrade(config, source)
    accounts = sa.Table("accounts", sa.MetaData(), autoload_with=engine)
    before_tables = set(inspect(engine).get_table_names())
    with engine.begin() as connection:
        details = (
            {"email": "migration@example.test", "client_salt": "salt", "client_iterations": 600_000, "auth_hash": "hash"}
            if direction == "upgrade" else {"subject": "00000000-0000-0000-0000-000000000001"}
        )
        connection.execute(accounts.insert().values(display_name="Keep", ui_locale="en", **details))
    with pytest.raises(RuntimeError, match="accounts table must be empty"):
        getattr(command, direction)(config, target)
    assert _revision(engine) == source
    assert set(inspect(engine).get_table_names()) == before_tables
    with engine.connect() as connection:
        assert connection.scalar(sa.select(accounts.c.display_name)) == "Keep"


def test_0037_refuses_partial_account_schema_before_ddl(fresh_db):
    url, engine = fresh_db
    config = _alembic(url)
    command.upgrade(config, "0036")
    with engine.begin() as connection:
        connection.execute(text("ALTER TABLE accounts ADD COLUMN subject VARCHAR(36)"))
    with pytest.raises(RuntimeError, match="either complete schema"):
        command.upgrade(config, "0037")
    assert _revision(engine) == "0036"
    assert inspect(engine).has_table("email_codes")
    assert not inspect(engine).has_table("deleted_subjects")

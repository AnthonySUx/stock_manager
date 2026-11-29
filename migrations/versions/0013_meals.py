"""Add meal plans, entries, and meal links for cook history.

Revision ID: 0013
Revises: 0012
"""

import sqlalchemy as sa
from alembic import context, op

revision = "0013"
down_revision = "0012"
branch_labels = None
depends_on = None

_HISTORY = "recipe_usage_history"
_HISTORY_FK = "fk_recipe_usage_history_meal_id"
_HISTORY_INDEX = "ix_recipe_usage_history_meal_id"


def _history_batch(*, upgraded: bool = False):
    if not context.is_offline_mode():
        return op.batch_alter_table(_HISTORY)
    metadata = sa.MetaData()
    sa.Table("recipes", metadata, sa.Column("id", sa.Integer, primary_key=True))
    table = sa.Table(
        _HISTORY,
        metadata,
        sa.Column("id", sa.Integer, primary_key=True),
        sa.Column("recipe_id", sa.Integer, sa.ForeignKey("recipes.id"), nullable=False),
        sa.Column("event_type", sa.String(20), nullable=False),
        sa.Column("created_at", sa.DateTime, nullable=False, server_default=sa.func.now()),
        sa.Column("metadata_json", sa.Text),
    )
    if upgraded:
        sa.Table("meals", metadata, sa.Column("id", sa.Integer, primary_key=True))
        table.append_column(sa.Column("meal_id", sa.Integer))
        table.append_constraint(sa.ForeignKeyConstraint(
            ["meal_id"], ["meals.id"], name=_HISTORY_FK, ondelete="SET NULL",
        ))
        sa.Index(_HISTORY_INDEX, table.c.meal_id)
    return op.batch_alter_table(_HISTORY, copy_from=table)


def upgrade() -> None:
    inspector = None if context.is_offline_mode() else sa.inspect(op.get_bind())
    existing = set() if inspector is None else set(inspector.get_table_names())

    if "meals" not in existing:
        op.create_table(
            "meals",
            sa.Column("id", sa.Integer, primary_key=True),
            sa.Column("date", sa.Date, nullable=False),
            sa.Column("slot", sa.String(20), nullable=False),
            sa.Column("status", sa.String(10), nullable=False, server_default="planned"),
            sa.Column("note", sa.String(200)),
            sa.Column(
                "created_by_member_id", sa.Integer,
                sa.ForeignKey("household_members.id", ondelete="SET NULL"),
            ),
            sa.Column("created_at", sa.DateTime, nullable=False, server_default=sa.func.now()),
            sa.Column("updated_at", sa.DateTime, nullable=False, server_default=sa.func.now()),
            sa.CheckConstraint(
                "HEX(slot) IN (HEX('breakfast'), HEX('lunch'), HEX('afternoon_tea'), "
                "HEX('dinner'), HEX('late_night'))", name="ck_meals_slot",
            ),
            sa.CheckConstraint(
                "HEX(status) IN (HEX('planned'), HEX('done'), HEX('skipped'))", name="ck_meals_status",
            ),
        )
        op.create_index("ix_meals_date", "meals", ["date"])

    if "meal_entries" not in existing:
        op.create_table(
            "meal_entries",
            sa.Column("id", sa.Integer, primary_key=True),
            sa.Column("meal_id", sa.Integer, sa.ForeignKey("meals.id", ondelete="CASCADE"), nullable=False),
            sa.Column("position", sa.Integer, nullable=False),
            sa.Column("recipe_id", sa.Integer, sa.ForeignKey("recipes.id", ondelete="RESTRICT")),
            sa.Column("text", sa.String(100)),
            sa.CheckConstraint(
                "(recipe_id IS NULL) <> (text IS NULL)", name="ck_meal_entries_content",
            ),
        )
        op.create_index("ix_meal_entries_meal_id", "meal_entries", ["meal_id"])
        op.create_index("ix_meal_entries_recipe_id", "meal_entries", ["recipe_id"])

    if inspector is not None and "meal_id" in {c["name"] for c in inspector.get_columns(_HISTORY)}:
        return
    if op.get_context().dialect.name == "sqlite":
        with _history_batch() as batch:
            batch.add_column(sa.Column("meal_id", sa.Integer))
            batch.create_foreign_key(_HISTORY_FK, "meals", ["meal_id"], ["id"], ondelete="SET NULL")
    else:
        op.add_column(_HISTORY, sa.Column("meal_id", sa.Integer))
        op.create_foreign_key(_HISTORY_FK, _HISTORY, "meals", ["meal_id"], ["id"], ondelete="SET NULL")
    op.create_index(_HISTORY_INDEX, _HISTORY, ["meal_id"])


def downgrade() -> None:
    if op.get_context().dialect.name == "sqlite":
        with _history_batch(upgraded=True) as batch:
            batch.drop_constraint(_HISTORY_FK, type_="foreignkey")
            batch.drop_index(_HISTORY_INDEX)
            batch.drop_column("meal_id")
    else:
        op.drop_constraint(_HISTORY_FK, _HISTORY, type_="foreignkey")
        op.drop_index(_HISTORY_INDEX, table_name=_HISTORY)
        op.drop_column(_HISTORY, "meal_id")
    op.drop_table("meal_entries")
    op.drop_table("meals")

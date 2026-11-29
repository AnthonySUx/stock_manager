"""Add household activity and record creators.

Revision ID: 0018
Revises: 0017
"""

import sqlalchemy as sa
from alembic import context, op

revision = "0018"
down_revision = "0017"
branch_labels = None
depends_on = None

_CREATORS = (
    ("items", "created_by_member_id"),
    ("restock_items", "created_by_member_id"),
    ("recipes", "created_by_member_id"),
    ("recipe_photos", "created_by_member_id"),
    ("recipe_usage_history", "cooked_by_member_id"),
)


def _change_creator(table, column, *, add):
    name = f"fk_{table}_{column}"
    if op.get_context().dialect.name == "sqlite":
        if context.is_offline_mode():
            if add:
                op.execute(
                    f"ALTER TABLE {table} ADD COLUMN {column} INTEGER "
                    f"REFERENCES household_members(id) ON DELETE SET NULL"
                )
            else:
                op.drop_column(table, column)
            return
        with op.batch_alter_table(table) as batch:
            if add:
                batch.add_column(sa.Column(column, sa.Integer))
                batch.create_foreign_key(name, "household_members", [column], ["id"], ondelete="SET NULL")
            else:
                batch.drop_constraint(name, type_="foreignkey")
                batch.drop_column(column)
    elif add:
        op.add_column(table, sa.Column(column, sa.Integer))
        op.create_foreign_key(name, table, "household_members", [column], ["id"], ondelete="SET NULL")
    else:
        op.drop_constraint(name, table, type_="foreignkey")
        op.drop_column(table, column)


def upgrade() -> None:
    inspector = None if context.is_offline_mode() else sa.inspect(op.get_bind())
    for table, column in _CREATORS:
        if inspector is None or column not in {c["name"] for c in inspector.get_columns(table)}:
            _change_creator(table, column, add=True)
    if inspector is not None and inspector.has_table("activity_log"):
        return
    op.create_table(
        "activity_log",
        sa.Column("id", sa.Integer, primary_key=True),
        sa.Column("occurred_at", sa.DateTime, nullable=False, server_default=sa.func.now()),
        sa.Column("operation_id", sa.String(36), nullable=False),
        sa.Column("member_id", sa.Integer, sa.ForeignKey("household_members.id", ondelete="SET NULL")),
        sa.Column("source", sa.String(8), nullable=False),
        sa.Column("action", sa.String(80), nullable=False),
        sa.Column("entity_type", sa.String(50), nullable=False),
        sa.Column("entity_id", sa.String(255), nullable=False),
        sa.Column("changes", sa.JSON, nullable=False),
        sa.CheckConstraint("HEX(source) IN (HEX('app'), HEX('system'))", name="ck_activity_log_source"),
    )
    op.create_index("ix_activity_log_occurred_at", "activity_log", ["occurred_at"])
    op.create_index("ix_activity_log_member_id", "activity_log", ["member_id"])
    op.create_index("ix_activity_log_entity", "activity_log", ["entity_type", "entity_id"])


def downgrade() -> None:
    op.drop_table("activity_log")
    for table, column in reversed(_CREATORS):
        _change_creator(table, column, add=False)

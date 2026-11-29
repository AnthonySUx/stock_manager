"""Add household meal wishes and member votes.

Revision ID: 0014
Revises: 0013
"""

import sqlalchemy as sa
from alembic import context, op

revision = "0014"
down_revision = "0013"
branch_labels = None
depends_on = None


def _create_votes(table, target_column, target_table):
    op.create_table(
        table,
        sa.Column(target_column, sa.Integer, sa.ForeignKey(f"{target_table}.id", ondelete="CASCADE"),
                  primary_key=True),
        sa.Column("member_id", sa.Integer, sa.ForeignKey("household_members.id", ondelete="RESTRICT"),
                  primary_key=True),
        sa.Column("value", sa.String(8), nullable=False),
        sa.Column("updated_at", sa.DateTime, nullable=False, server_default=sa.func.now()),
        sa.CheckConstraint(
            "HEX(value) IN (HEX('want'), HEX('neutral'), HEX('not_want'))", name=f"ck_{table}_value",
        ),
    )


def upgrade() -> None:
    existing = set()
    if not context.is_offline_mode():
        existing = set(sa.inspect(op.get_bind()).get_table_names())

    if "meal_wishes" not in existing:
        op.create_table(
            "meal_wishes",
            sa.Column("id", sa.Integer, primary_key=True),
            sa.Column("recipe_id", sa.Integer, sa.ForeignKey("recipes.id", ondelete="RESTRICT")),
            sa.Column("text", sa.String(100)),
            sa.Column("target_date", sa.Date),
            sa.Column("target_slot", sa.String(20)),
            sa.Column(
                "proposed_by_member_id", sa.Integer,
                sa.ForeignKey("household_members.id", ondelete="RESTRICT"), nullable=False,
            ),
            sa.Column("status", sa.String(10), nullable=False, server_default="open"),
            sa.Column("meal_id", sa.Integer, sa.ForeignKey("meals.id", ondelete="SET NULL")),
            sa.Column("created_at", sa.DateTime, nullable=False, server_default=sa.func.now()),
            sa.CheckConstraint(
                "(recipe_id IS NULL) <> (text IS NULL)", name="ck_meal_wishes_content",
            ),
            sa.CheckConstraint(
                "HEX(target_slot) IN (HEX('breakfast'), HEX('lunch'), HEX('afternoon_tea'), "
                "HEX('dinner'), HEX('late_night')) OR target_slot IS NULL",
                name="ck_meal_wishes_target_slot",
            ),
            sa.CheckConstraint(
                "HEX(status) IN (HEX('open'), HEX('planned'), HEX('dismissed'))",
                name="ck_meal_wishes_status",
            ),
        )
        op.create_index("ix_meal_wishes_recipe_id", "meal_wishes", ["recipe_id"])
        op.create_index("ix_meal_wishes_status", "meal_wishes", ["status"])
    if "meal_wish_votes" not in existing:
        _create_votes("meal_wish_votes", "wish_id", "meal_wishes")
    if "meal_entry_votes" not in existing:
        _create_votes("meal_entry_votes", "entry_id", "meal_entries")


def downgrade() -> None:
    op.drop_table("meal_entry_votes")
    op.drop_table("meal_wish_votes")
    op.drop_table("meal_wishes")

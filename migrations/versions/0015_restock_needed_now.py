"""Add the needed-now timestamp to shopping list items.

Revision ID: 0015
Revises: 0014
"""

import sqlalchemy as sa
from alembic import context, op

revision = "0015"
down_revision = "0014"
branch_labels = None
depends_on = None


def upgrade() -> None:
    if not context.is_offline_mode():
        columns = sa.inspect(op.get_bind()).get_columns("restock_items")
        if any(column["name"] == "needed_now_at" for column in columns):
            return
    op.add_column("restock_items", sa.Column("needed_now_at", sa.DateTime))


def downgrade() -> None:
    op.drop_column("restock_items", "needed_now_at")

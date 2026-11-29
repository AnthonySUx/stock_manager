"""Add optional product labels to stock, restock, and receipt aliases.

Revision ID: 0016
Revises: 0015
"""

import sqlalchemy as sa
from alembic import context, op

revision = "0016"
down_revision = "0015"
branch_labels = None
depends_on = None

_COLUMNS = (
    ("items", "label"),
    ("restock_items", "label"),
    ("receipt_item_aliases", "confirmed_label"),
)


def upgrade() -> None:
    inspector = None if context.is_offline_mode() else sa.inspect(op.get_bind())
    for table, name in _COLUMNS:
        if inspector is None or not any(column["name"] == name for column in inspector.get_columns(table)):
            op.add_column(table, sa.Column(name, sa.String(100)))


def downgrade() -> None:
    for table, name in reversed(_COLUMNS):
        op.drop_column(table, name)

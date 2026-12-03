"""Persist the display provenance of restock units."""

import sqlalchemy as sa
from alembic import context, op

revision = "0031"
down_revision = "0030"
branch_labels = None
depends_on = None


def upgrade() -> None:
    if not context.is_offline_mode():
        columns = sa.inspect(op.get_bind()).get_columns("restock_items")
        if any(column["name"] == "unit_source" for column in columns):
            return
    op.add_column("restock_items", sa.Column("unit_source", sa.String(16), nullable=True))


def downgrade() -> None:
    op.drop_column("restock_items", "unit_source")

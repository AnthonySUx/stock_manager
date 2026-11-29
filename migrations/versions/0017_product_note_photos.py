"""Add reusable product photos for shopping list notes.

Revision ID: 0017
Revises: 0016
"""

import sqlalchemy as sa
from alembic import context, op

revision = "0017"
down_revision = "0016"
branch_labels = None
depends_on = None

_TABLE = "product_note_photos"


def upgrade() -> None:
    if not context.is_offline_mode() and sa.inspect(op.get_bind()).has_table(_TABLE):
        return
    op.create_table(
        _TABLE,
        sa.Column("id", sa.Integer, primary_key=True),
        sa.Column("product_key", sa.String(510), nullable=False),
        sa.Column("display_name", sa.String(255), nullable=False),
        sa.Column("sha256", sa.String(64), nullable=False),
        sa.Column("width", sa.Integer, nullable=False),
        sa.Column("height", sa.Integer, nullable=False),
        sa.Column("byte_size", sa.Integer, nullable=False),
        sa.Column("position", sa.Integer, nullable=False),
        sa.Column(
            "created_by_member_id", sa.Integer,
            sa.ForeignKey("household_members.id", ondelete="SET NULL"),
        ),
        sa.Column("created_at", sa.DateTime, nullable=False, server_default=sa.func.now()),
        mysql_charset="utf8mb4",
        mysql_collate="utf8mb4_bin",
    )
    op.create_index("ix_product_note_photos_product_key", _TABLE, ["product_key"])
    op.create_index("ix_product_note_photos_sha256", _TABLE, ["sha256"])


def downgrade() -> None:
    op.drop_table(_TABLE)

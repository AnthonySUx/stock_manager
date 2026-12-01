"""Keep recipe update timestamps distinct for edits within one second."""

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import mysql

revision = "0028"
down_revision = "0027"
branch_labels = None
depends_on = None


def _alter_precision(precision: int) -> None:
    if op.get_context().dialect.name == "mysql":
        op.alter_column(
            "recipes", "updated_at", type_=mysql.DATETIME(fsp=precision),
            existing_nullable=False, server_default=sa.text(f"CURRENT_TIMESTAMP({precision})"),
        )


def upgrade() -> None:
    _alter_precision(6)


def downgrade() -> None:
    _alter_precision(0)

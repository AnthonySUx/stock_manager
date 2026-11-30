"""Allow inventory rows to record a completed cross-space move."""

import sqlalchemy as sa
from alembic import context, op

from migrations.space_schema_0024 import tables as original_tables

revision = "0026"
down_revision = "0025"
branch_labels = None
depends_on = None

_CHECK_NAME = "ck_items_status"
_STATUSES = "HEX('active'), HEX('expiring soon'), HEX('expired'), HEX('consumed')"


def _replace_check(*, moved: bool) -> None:
    values = _STATUSES + (", HEX('moved')" if moved else "")
    check = f"HEX(status) IN ({values})"
    if op.get_context().dialect.name == "mysql":
        op.execute(f"ALTER TABLE items DROP CHECK {_CHECK_NAME}, ADD CONSTRAINT {_CHECK_NAME} CHECK ({check})")
        return

    kwargs = {}
    if context.is_offline_mode() and op.get_context().dialect.name == "sqlite":
        items = original_tables()["items"]
        items.append_column(sa.Column(
            "space_id", sa.Integer, sa.ForeignKey("spaces.id", name="fk_items_space", ondelete="CASCADE"),
            nullable=False,
        ))
        sa.Index("ix_items_space_status_expiration", items.c.space_id, items.c.status,
                 items.c.current_expiration_date, items.c.id)
        kwargs["copy_from"] = items
    with op.batch_alter_table("items", **kwargs) as batch:
        batch.drop_constraint(_CHECK_NAME, type_="check")
        batch.create_check_constraint(_CHECK_NAME, check)


def upgrade() -> None:
    _replace_check(moved=True)


def downgrade() -> None:
    # A pre-0026 server can still use moved rows as zero-stock purchase history.
    op.execute("UPDATE items SET status='consumed' WHERE HEX(status)=HEX('moved')")
    _replace_check(moved=False)

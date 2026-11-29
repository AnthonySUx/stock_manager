"""Allow stock items to reference a household member as owner.

Revision ID: 0012
Revises: 0011
"""

from importlib import import_module

import sqlalchemy as sa
from alembic import context, op

revision = "0012"
down_revision = "0011"
branch_labels = None
depends_on = None

_TABLE = "items"
_COLUMN = "owner_member_id"
_FK = "fk_items_owner_member_id"
_INDEX = "ix_items_owner_member_id"


def _owner_batch(*, upgraded: bool = False):
    if not context.is_offline_mode():
        return op.batch_alter_table(_TABLE)
    prior = import_module("migrations.versions.0007_numeric_quantities_and_indexes")
    table = prior._sqlite_quantity_table(_TABLE, upgraded=True, has_updated_at=False)
    sa.Index("ix_items_status", table.c.status)
    if upgraded:
        sa.Table("household_members", table.metadata, sa.Column("id", sa.Integer, primary_key=True))
        table.append_column(sa.Column(_COLUMN, sa.Integer))
        table.append_constraint(sa.ForeignKeyConstraint(
            [_COLUMN], ["household_members.id"], name=_FK, ondelete="SET NULL",
        ))
        sa.Index(_INDEX, table.c[_COLUMN])
    return op.batch_alter_table(_TABLE, copy_from=table)


def upgrade() -> None:
    if not context.is_offline_mode():
        columns = sa.inspect(op.get_bind()).get_columns(_TABLE)
        if any(column["name"] == _COLUMN for column in columns):
            return

    if context.get_context().dialect.name == "sqlite":
        with _owner_batch() as batch:
            batch.add_column(sa.Column(_COLUMN, sa.Integer))
            batch.create_foreign_key(
                _FK, "household_members", [_COLUMN], ["id"], ondelete="SET NULL",
            )
    else:
        op.add_column(_TABLE, sa.Column(_COLUMN, sa.Integer))
        op.create_foreign_key(
            _FK, _TABLE, "household_members", [_COLUMN], ["id"], ondelete="SET NULL",
        )
    op.create_index(_INDEX, _TABLE, [_COLUMN])


def downgrade() -> None:
    if context.get_context().dialect.name == "sqlite":
        with _owner_batch(upgraded=True) as batch:
            batch.drop_constraint(_FK, type_="foreignkey")
            batch.drop_index(_INDEX)
            batch.drop_column(_COLUMN)
        return
    op.drop_constraint(_FK, _TABLE, type_="foreignkey")
    op.drop_index(_INDEX, table_name=_TABLE)
    op.drop_column(_TABLE, _COLUMN)

"""Allow screenshot-text recipe parsing jobs.

Revision ID: 0020
Revises: 0019
"""

import sqlalchemy as sa
from alembic import context, op

revision = "0020"
down_revision = "0019"
branch_labels = None
depends_on = None

_TABLE = "ai_jobs"
_CHECK = "ck_ai_jobs_kind"
_INTAKE = "HEX(kind) IN (HEX('intake_parse'))"
_BOTH = "HEX(kind) IN (HEX('intake_parse'), HEX('recipe_parse'))"


def _sqlite_table(kind_check):
    """Describe the old table for SQLite batch operations in offline SQL."""
    return sa.Table(
        _TABLE, sa.MetaData(),
        sa.Column("id", sa.String(36), primary_key=True),
        sa.Column("kind", sa.String(32), nullable=False),
        sa.Column("status", sa.String(16), nullable=False),
        sa.Column("error_code", sa.String(80)),
        sa.Column("member_id", sa.Integer, sa.ForeignKey("household_members.id", ondelete="SET NULL")),
        sa.Column("request", sa.JSON, nullable=False),
        sa.Column("result", sa.JSON(none_as_null=True)),
        sa.Column("created_at", sa.DateTime, nullable=False, server_default=sa.func.now(), index=True),
        sa.Column("started_at", sa.DateTime),
        sa.Column("finished_at", sa.DateTime),
        sa.Column("expires_at", sa.DateTime, index=True),
        sa.CheckConstraint(kind_check, name=_CHECK),
        sa.CheckConstraint(
            "HEX(status) IN (HEX('queued'), HEX('running'), HEX('succeeded'), HEX('failed'), HEX('cancelled'))",
            name="ck_ai_jobs_status",
        ),
    )


def _replace_kind_check(previous: str, replacement: str) -> None:
    if op.get_context().dialect.name == "sqlite":
        copy_from = _sqlite_table(previous) if context.is_offline_mode() else None
        with op.batch_alter_table(_TABLE, copy_from=copy_from) as batch:
            batch.drop_constraint(_CHECK, type_="check")
            batch.create_check_constraint(_CHECK, replacement)
    else:
        op.drop_constraint(_CHECK, _TABLE, type_="check")
        op.create_check_constraint(_CHECK, _TABLE, replacement)


def upgrade() -> None:
    _replace_kind_check(_INTAKE, _BOTH)


def downgrade() -> None:
    op.execute("DELETE FROM ai_jobs WHERE HEX(kind) = HEX('recipe_parse')")
    _replace_kind_check(_BOTH, _INTAKE)

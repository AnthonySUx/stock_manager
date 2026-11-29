"""Create the AI job queue.

Revision ID: 0019
Revises: 0018
"""

import sqlalchemy as sa
from alembic import context, op

revision = "0019"
down_revision = "0018"
branch_labels = None
depends_on = None


def upgrade() -> None:
    if not context.is_offline_mode() and sa.inspect(op.get_bind()).has_table("ai_jobs"):
        return
    op.create_table(
        "ai_jobs",
        sa.Column("id", sa.String(36), primary_key=True),
        sa.Column("kind", sa.String(32), nullable=False),
        sa.Column("status", sa.String(16), nullable=False),
        sa.Column("error_code", sa.String(80)),
        sa.Column("member_id", sa.Integer, sa.ForeignKey("household_members.id", ondelete="SET NULL")),
        sa.Column("request", sa.JSON, nullable=False),
        sa.Column("result", sa.JSON(none_as_null=True)),
        sa.Column("created_at", sa.DateTime, nullable=False, server_default=sa.func.now()),
        sa.Column("started_at", sa.DateTime),
        sa.Column("finished_at", sa.DateTime),
        sa.Column("expires_at", sa.DateTime),
        sa.CheckConstraint("HEX(kind) IN (HEX('intake_parse'))", name="ck_ai_jobs_kind"),
        sa.CheckConstraint(
            "HEX(status) IN (HEX('queued'), HEX('running'), HEX('succeeded'), HEX('failed'), HEX('cancelled'))",
            name="ck_ai_jobs_status",
        ),
    )
    op.create_index("ix_ai_jobs_created_at", "ai_jobs", ["created_at"])
    op.create_index("ix_ai_jobs_expires_at", "ai_jobs", ["expires_at"])


def downgrade() -> None:
    op.drop_table("ai_jobs")

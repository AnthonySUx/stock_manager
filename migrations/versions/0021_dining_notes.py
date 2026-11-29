"""Add dining notes, their photos, and the recipe guess job kind.

Revision ID: 0021
Revises: 0020
"""

import sqlalchemy as sa
from alembic import context, op

revision = "0021"
down_revision = "0020"
branch_labels = None
depends_on = None

_PREVIOUS = "HEX(kind) IN (HEX('intake_parse'), HEX('recipe_parse'))"
_GUESS = "HEX(kind) IN (HEX('intake_parse'), HEX('recipe_parse'), HEX('recipe_guess'))"
_KIND_CHECK = "ck_ai_jobs_kind"


def _sqlite_jobs(kind_check):
    return sa.Table(
        "ai_jobs", sa.MetaData(),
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
        sa.CheckConstraint(kind_check, name=_KIND_CHECK),
        sa.CheckConstraint(
            "HEX(status) IN (HEX('queued'), HEX('running'), HEX('succeeded'), HEX('failed'), HEX('cancelled'))",
            name="ck_ai_jobs_status",
        ),
    )


def _change_kind(previous: str, replacement: str) -> None:
    if op.get_context().dialect.name == "sqlite":
        copy_from = _sqlite_jobs(previous) if context.is_offline_mode() else None
        with op.batch_alter_table("ai_jobs", copy_from=copy_from) as batch:
            batch.drop_constraint(_KIND_CHECK, type_="check")
            batch.create_check_constraint(_KIND_CHECK, replacement)
    else:
        op.drop_constraint(_KIND_CHECK, "ai_jobs", type_="check")
        op.create_check_constraint(_KIND_CHECK, "ai_jobs", replacement)


def upgrade() -> None:
    inspector = None if context.is_offline_mode() else sa.inspect(op.get_bind())
    if inspector is None or not inspector.has_table("dining_notes"):
        op.create_table(
            "dining_notes",
            sa.Column("id", sa.Integer, primary_key=True),
            sa.Column("title", sa.String(100), nullable=False),
            sa.Column("place", sa.String(100)),
            sa.Column("eaten_on", sa.Date, nullable=False),
            sa.Column("taste_notes", sa.Text),
            sa.Column("rating", sa.Integer),
            sa.Column("member_id", sa.Integer, sa.ForeignKey("household_members.id", ondelete="SET NULL")),
            sa.Column("recipe_id", sa.Integer, sa.ForeignKey("recipes.id", ondelete="SET NULL")),
            sa.Column("created_at", sa.DateTime, nullable=False, server_default=sa.func.now()),
            sa.Column("updated_at", sa.DateTime, nullable=False, server_default=sa.func.now()),
            sa.CheckConstraint("rating BETWEEN 1 AND 5", name="ck_dining_notes_rating"),
        )
        op.create_index("ix_dining_notes_eaten_on", "dining_notes", ["eaten_on"])
        op.create_index("ix_dining_notes_recipe_id", "dining_notes", ["recipe_id"])

    if inspector is None or not inspector.has_table("dining_note_photos"):
        op.create_table(
            "dining_note_photos",
            sa.Column("id", sa.Integer, primary_key=True),
            sa.Column("note_id", sa.Integer, sa.ForeignKey("dining_notes.id", ondelete="CASCADE"), nullable=False),
            sa.Column("sha256", sa.String(64), nullable=False),
            sa.Column("position", sa.Integer, nullable=False),
            sa.Column("created_at", sa.DateTime, nullable=False, server_default=sa.func.now()),
        )
        op.create_index("ix_dining_note_photos_note_id", "dining_note_photos", ["note_id"])
        op.create_index("ix_dining_note_photos_sha256", "dining_note_photos", ["sha256"])
    _change_kind(_PREVIOUS, _GUESS)


def downgrade() -> None:
    op.execute("DELETE FROM ai_jobs WHERE HEX(kind) = HEX('recipe_guess')")
    _change_kind(_GUESS, _PREVIOUS)
    op.drop_table("dining_note_photos")
    op.drop_table("dining_notes")

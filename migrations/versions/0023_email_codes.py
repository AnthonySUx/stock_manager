"""Add email verification timestamps and one-time codes."""

import sqlalchemy as sa
from alembic import context, op

revision = "0023"
down_revision = "0022"
branch_labels = None
depends_on = None


def upgrade() -> None:
    inspector = None if context.is_offline_mode() else sa.inspect(op.get_bind())
    if inspector is None or "email_verified_at" not in {column["name"] for column in inspector.get_columns("accounts")}:
        op.add_column("accounts", sa.Column("email_verified_at", sa.DateTime))
    if inspector is None or not inspector.has_table("email_codes"):
        op.create_table(
            "email_codes",
            sa.Column("id", sa.String(36), primary_key=True),
            sa.Column("purpose", sa.String(16), nullable=False),
            sa.Column("email", sa.String(254), nullable=False),
            sa.Column("account_id", sa.Integer, sa.ForeignKey("accounts.id", ondelete="CASCADE")),
            sa.Column("code_hash", sa.String(64), nullable=False),
            sa.Column("attempts", sa.Integer, nullable=False, server_default="0"),
            sa.Column("expires_at", sa.DateTime, nullable=False),
            sa.Column("used_at", sa.DateTime),
            sa.CheckConstraint("purpose IN ('register', 'reset', 'change_email')", name="ck_email_codes_purpose"),
        )
        op.create_index("ix_email_codes_email_purpose_used", "email_codes", ["email", "purpose", "used_at"])
        op.create_index("ix_email_codes_account_purpose_used", "email_codes", ["account_id", "purpose", "used_at"])
        op.create_index("ix_email_codes_expires_at", "email_codes", ["expires_at"])


def downgrade() -> None:
    op.drop_table("email_codes")
    op.drop_column("accounts", "email_verified_at")

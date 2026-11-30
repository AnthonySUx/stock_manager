"""Add personal accounts and per-device sessions."""

import sqlalchemy as sa
from alembic import context, op

revision = "0022"
down_revision = "0021"
branch_labels = None
depends_on = None


def upgrade() -> None:
    inspector = None if context.is_offline_mode() else sa.inspect(op.get_bind())
    if inspector is None or not inspector.has_table("accounts"):
        op.create_table(
            "accounts",
            sa.Column("id", sa.Integer, primary_key=True),
            sa.Column("email", sa.String(254), nullable=False, unique=True),
            sa.Column("display_name", sa.String(100), nullable=False),
            sa.Column("ui_locale", sa.String(5), nullable=False),
            sa.Column("client_salt", sa.String(22), nullable=False),
            sa.Column("client_iterations", sa.Integer, nullable=False),
            sa.Column("auth_hash", sa.String(100), nullable=False),
            sa.Column("created_at", sa.DateTime, nullable=False, server_default=sa.func.now()),
            sqlite_autoincrement=True,
        )
    if inspector is None or not inspector.has_table("account_sessions"):
        op.create_table(
            "account_sessions",
            sa.Column("id", sa.Integer, primary_key=True),
            sa.Column("account_id", sa.Integer, sa.ForeignKey("accounts.id", ondelete="CASCADE"), nullable=False),
            sa.Column("token_hash", sa.String(64), nullable=False, unique=True),
            sa.Column("device_name", sa.String(100), nullable=False),
            sa.Column("created_at", sa.DateTime, nullable=False, server_default=sa.func.now()),
            sa.Column("last_used_at", sa.DateTime, nullable=False),
            sqlite_autoincrement=True,
        )
        op.create_index("ix_account_sessions_account_id", "account_sessions", ["account_id"])
        op.create_index("ix_account_sessions_last_used_at", "account_sessions", ["last_used_at"])


def downgrade() -> None:
    op.drop_table("account_sessions")
    op.drop_table("accounts")

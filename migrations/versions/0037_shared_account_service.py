"""Replace empty local credentials with shared account identities."""

import sqlalchemy as sa
from alembic import context, op

revision = "0037"
down_revision = "0036"
branch_labels = None
depends_on = None

_ACCOUNT_CONVENTION = {"uq": "uq_%(table_name)s_%(column_0_name)s"}


def _guard():
    if context.is_offline_mode():
        raise RuntimeError("Run the account service migration online to verify that accounts is empty")
    connection = op.get_bind()
    if connection.scalar(sa.text("SELECT 1 FROM accounts LIMIT 1")) is not None:
        raise RuntimeError("The accounts table must be empty before changing account service schemas")
    return connection


def upgrade():
    connection = _guard()
    inspector = sa.inspect(connection)
    columns = {column["name"] for column in inspector.get_columns("accounts")}
    session_columns = {column["name"] for column in inspector.get_columns("account_sessions")}
    has_deleted_subjects = inspector.has_table("deleted_subjects")
    partial = "Account tables do not match either complete schema. Restore a verified backup before retrying."
    if "subject" in columns:
        expected = {"id", "subject", "display_name", "ui_locale", "session_version", "state", "deleted_seen_at", "created_at"}
        if (
            columns - {"email_verified_at"} != expected or "session_version" not in session_columns
            or not has_deleted_subjects
            or {column["name"] for column in inspector.get_columns("deleted_subjects")} != {"subject", "deleted_at"}
        ):
            raise RuntimeError(partial)
        if inspector.has_table("email_codes"):
            op.drop_table("email_codes")
        if "email_verified_at" in columns:
            op.drop_column("accounts", "email_verified_at")
        return
    legacy = {"id", "email", "display_name", "ui_locale", "client_salt", "client_iterations",
              "auth_hash", "created_at", "email_verified_at"}
    if columns != legacy or "session_version" in session_columns or has_deleted_subjects:
        raise RuntimeError(partial)
    email_keys = [
        item["name"] for item in inspector.get_unique_constraints("accounts")
        if item["column_names"] == ["email"]
    ]
    if len(email_keys) != 1:
        raise RuntimeError(partial)
    if inspector.has_table("email_codes"):
        op.drop_table("email_codes")
    email_unique = email_keys[0]
    with op.batch_alter_table("accounts", naming_convention=_ACCOUNT_CONVENTION, table_kwargs={"sqlite_autoincrement": True}) as batch:
        batch.drop_constraint(email_unique or "uq_accounts_email", type_="unique")
        for column in ("email", "client_salt", "client_iterations", "auth_hash", "email_verified_at"):
            batch.drop_column(column)
        batch.alter_column("display_name", existing_type=sa.String(100), type_=sa.String(30), existing_nullable=False)
        batch.add_column(sa.Column("subject", sa.String(36), nullable=False))
        batch.add_column(sa.Column("session_version", sa.Integer, nullable=False, server_default="1"))
        batch.add_column(sa.Column("state", sa.String(7), nullable=False, server_default="active"))
        batch.add_column(sa.Column("deleted_seen_at", sa.DateTime))
        batch.create_unique_constraint("uq_accounts_subject", ["subject"])
        batch.create_check_constraint("ck_accounts_state", "state IN ('active', 'deleted')")
        batch.create_check_constraint("ck_accounts_session_version", "session_version >= 1")
    op.add_column("account_sessions", sa.Column("session_version", sa.Integer, nullable=False, server_default="1"))
    op.create_table(
        "deleted_subjects", sa.Column("subject", sa.String(36), primary_key=True),
        sa.Column("deleted_at", sa.DateTime, nullable=False),
    )


def downgrade():
    connection = _guard()
    if connection.scalar(sa.text("SELECT 1 FROM deleted_subjects LIMIT 1")) is not None:
        raise RuntimeError("Downgrade would remove permanent account deletion records")
    op.drop_table("deleted_subjects")
    op.drop_column("account_sessions", "session_version")
    with op.batch_alter_table("accounts", naming_convention=_ACCOUNT_CONVENTION, table_kwargs={"sqlite_autoincrement": True}) as batch:
        batch.drop_constraint("ck_accounts_session_version", type_="check")
        batch.drop_constraint("ck_accounts_state", type_="check")
        batch.drop_constraint("uq_accounts_subject", type_="unique")
        for column in ("subject", "session_version", "state", "deleted_seen_at"):
            batch.drop_column(column)
        batch.alter_column("display_name", existing_type=sa.String(30), type_=sa.String(100), existing_nullable=False)
        batch.add_column(sa.Column("email", sa.String(254), nullable=False))
        batch.add_column(sa.Column("client_salt", sa.String(22), nullable=False))
        batch.add_column(sa.Column("client_iterations", sa.Integer, nullable=False))
        batch.add_column(sa.Column("auth_hash", sa.String(100), nullable=False))
        batch.add_column(sa.Column("email_verified_at", sa.DateTime))
        batch.create_unique_constraint("uq_accounts_email", ["email"])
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

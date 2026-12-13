"""将成功写入的幂等记录与空间和账号一起清理。"""

from alembic import context, op
import sqlalchemy as sa

revision = "0033"
down_revision = "0032"
branch_labels = None
depends_on = None


def upgrade() -> None:
    # 旧版启动时可能已用模型建表，接管未标记版本的库时沿用该表。
    if not context.is_offline_mode() and sa.inspect(op.get_bind()).has_table("write_receipts"):
        return
    op.create_table(
        "write_receipts",
        sa.Column("id", sa.String(36), primary_key=True),
        sa.Column("space_id", sa.Integer(), sa.ForeignKey("spaces.id", ondelete="CASCADE"), nullable=False),
        sa.Column("account_id", sa.Integer(), sa.ForeignKey("accounts.id", ondelete="CASCADE")),
        sa.Column("request_key", sa.String(36), nullable=False),
        sa.Column("fingerprint", sa.String(64), nullable=False),
        sa.Column("status_code", sa.Integer()),
        sa.Column("response_json", sa.JSON(none_as_null=True)),
        sa.Column("created_at", sa.DateTime(), nullable=False),
        sa.UniqueConstraint("space_id", "request_key", name="uq_write_receipts_space_key"),
    )
    for column in ("created_at", "account_id"):
        op.create_index(f"ix_write_receipts_{column}", "write_receipts", [column])


def downgrade() -> None:
    op.drop_table("write_receipts")

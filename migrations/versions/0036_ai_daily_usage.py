"""记录按 UTC 日期统计的 AI 请求次数。"""

from alembic import context, op
import sqlalchemy as sa

revision = "0036"
down_revision = "0035"
branch_labels = None
depends_on = None


def upgrade() -> None:
    # 接管已经用模型建表的数据库时保留使用记录。
    if not context.is_offline_mode() and sa.inspect(op.get_bind()).has_table("ai_daily_usage"):
        return
    op.create_table(
        "ai_daily_usage",
        sa.Column("usage_date", sa.Date(), primary_key=True),
        sa.Column("scope", sa.String(64), primary_key=True),
        sa.Column("request_count", sa.Integer(), nullable=False),
    )


def downgrade() -> None:
    op.drop_table("ai_daily_usage")

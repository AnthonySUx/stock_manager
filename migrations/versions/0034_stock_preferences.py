"""保存空间共享的库存消耗和补货偏好。"""

from alembic import context, op
import sqlalchemy as sa

revision = "0034"
down_revision = "0033"
branch_labels = None
depends_on = None


def upgrade() -> None:
    # 接管由当前模型直接创建的数据库时，这些列可能已存在。
    existing = set()
    if not context.is_offline_mode():
        existing = {column["name"] for column in sa.inspect(op.get_bind()).get_columns("items")}
    for column in (
        sa.Column("daily_usage", sa.Numeric(12, 3)),
        sa.Column("low_stock_days", sa.Integer()),
        sa.Column("restock_quantity", sa.Numeric(12, 3)),
        sa.Column("plan_priority", sa.Boolean(), nullable=False, server_default="0"),
    ):
        if column.name not in existing:
            op.add_column("items", column)


def downgrade() -> None:
    for name in ("plan_priority", "restock_quantity", "low_stock_days", "daily_usage"):
        op.drop_column("items", name)

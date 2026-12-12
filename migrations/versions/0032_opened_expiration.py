"""开封后的到期日不能晚于包装期限。"""

from alembic import op

revision = "0032"
down_revision = "0031"
branch_labels = None
depends_on = None


# 两个方向只处理新旧规则结果不同的行，避免触发 ORM 的更新时间逻辑。
_EARLIER_PACKAGE = """
    opened_date IS NOT NULL AND opened_expiration_date IS NOT NULL
    AND unopened_expiration_date <> 'infinite'
    AND (opened_expiration_date = 'infinite' OR unopened_expiration_date < opened_expiration_date)
"""


def upgrade() -> None:
    op.execute(f"UPDATE items SET current_expiration_date = unopened_expiration_date WHERE {_EARLIER_PACKAGE}")


def downgrade() -> None:
    op.execute(f"UPDATE items SET current_expiration_date = opened_expiration_date WHERE {_EARLIER_PACKAGE}")

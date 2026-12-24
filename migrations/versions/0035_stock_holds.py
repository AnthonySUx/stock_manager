"""记录做饭时正在用的库存用量，只作提示。"""

from alembic import context, op
import sqlalchemy as sa

revision = "0035"
down_revision = "0034"
branch_labels = None
depends_on = None


def upgrade() -> None:
    # 旧版启动时可能已用模型建表，接管未标记版本的库时沿用该表。
    if not context.is_offline_mode() and sa.inspect(op.get_bind()).has_table("stock_holds"):
        return
    op.create_table(
        "stock_holds",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("space_id", sa.Integer(), sa.ForeignKey("spaces.id", ondelete="CASCADE"), nullable=False),
        sa.Column("cook_id", sa.String(36), nullable=False),
        sa.Column("dish_index", sa.Integer(), nullable=False),
        sa.Column("item_id", sa.Integer(), sa.ForeignKey("items.id", ondelete="CASCADE"), nullable=False),
        sa.Column("recipe_id", sa.Integer(), sa.ForeignKey("recipes.id", ondelete="SET NULL")),
        sa.Column("meal_id", sa.Integer(), sa.ForeignKey("meals.id", ondelete="SET NULL")),
        sa.Column("member_id", sa.Integer(), sa.ForeignKey("household_members.id", ondelete="SET NULL")),
        sa.Column("quantity", sa.Numeric(12, 3), nullable=False),
        sa.Column("quantity_unit", sa.String(50), nullable=False),
        sa.Column("created_at", sa.DateTime(), nullable=False),
        sa.Column("expires_at", sa.DateTime(), nullable=False),
        sa.UniqueConstraint(
            "space_id", "cook_id", "dish_index", "item_id", name="uq_stock_holds_cook_dish_item",
        ),
    )
    for column in ("item_id", "expires_at"):
        op.create_index(f"ix_stock_holds_{column}", "stock_holds", [column])


def downgrade() -> None:
    op.drop_table("stock_holds")

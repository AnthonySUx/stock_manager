"""Store source fingerprints and the published HowToCook translations."""
from hashlib import sha256

import sqlalchemy as sa
from alembic import context, op

revision = "0030"
down_revision = "0029"
branch_labels = None
depends_on = None


def upgrade() -> None:
    inspector = None if context.is_offline_mode() else sa.inspect(op.get_bind())
    has_hash = inspector and any(c["name"] == "source_sha256" for c in inspector.get_columns("recipes"))
    if not has_hash:
        op.add_column("recipes", sa.Column("source_sha256", sa.String(64)))
    if inspector:
        recipes = sa.table(
            "recipes", sa.column("id"), sa.column("source_type"), sa.column("raw_markdown"),
            sa.column("source_sha256"), sa.column("updated_at"),
        )
        conn = op.get_bind()
        originals = conn.execute(sa.select(recipes.c.id, recipes.c.raw_markdown).where(
            recipes.c.source_type == "howtocook", recipes.c.raw_markdown.is_not(None),
            recipes.c.source_sha256.is_(None),
        )).all()
        if originals:
            conn.execute(
                recipes.update().where(recipes.c.id == sa.bindparam("recipe_id")).values(
                    source_sha256=sa.bindparam("fingerprint"), updated_at=recipes.c.updated_at
                ),
                [{"recipe_id": row.id, "fingerprint": sha256(row.raw_markdown.encode("utf-8")).hexdigest()}
                 for row in originals],
            )
    if not inspector or not any(c["name"] == "concept_id" for c in inspector.get_columns("restock_items")):
        op.add_column("restock_items", sa.Column("concept_id", sa.String(64)))
    if not inspector or not inspector.has_table("recipe_translations"):
        op.create_table(
            "recipe_translations",
            sa.Column("recipe_id", sa.Integer(), sa.ForeignKey("recipes.id", ondelete="CASCADE"), primary_key=True),
            sa.Column("locale", sa.String(5), primary_key=True),
            sa.Column("title", sa.String(255), nullable=False),
            sa.Column("steps", sa.JSON(), nullable=False),
            sa.Column("ingredients", sa.JSON(), nullable=False),
            sa.Column("source_sha256", sa.String(64), nullable=False),
            sa.Column("translator", sa.String(120), nullable=False),
            sa.Column("reviewed", sa.Boolean(), nullable=False),
            sa.Column("lexicon_version", sa.Integer(), nullable=False),
            sa.Column("updated_at", sa.DateTime(), server_default=sa.func.now(), nullable=False),
        )


def downgrade() -> None:
    op.drop_table("recipe_translations")
    op.drop_column("restock_items", "concept_id")
    op.drop_column("recipes", "source_sha256")

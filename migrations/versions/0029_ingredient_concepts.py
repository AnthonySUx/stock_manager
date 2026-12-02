"""Store recipe ingredient concept and form identifiers."""

import sqlalchemy as sa
from alembic import context, op

revision = "0029"
down_revision = "0028"
branch_labels = None
depends_on = None


_TABLE = "recipe_ingredients"
_INDEX = "ix_recipe_ingredients_concept_id"


def upgrade() -> None:
    inspector = None if context.is_offline_mode() else sa.inspect(op.get_bind())
    columns = {column["name"] for column in inspector.get_columns(_TABLE)} if inspector else set()
    indexes = {index["name"] for index in inspector.get_indexes(_TABLE)} if inspector else set()

    # Adopt schemas already created by metadata and resume partial MySQL DDL.
    with op.batch_alter_table(_TABLE) as batch:
        for name, type_ in (
            ("concept_id", sa.String(64)), ("form_id", sa.String(64)), ("lexicon_version", sa.Integer()),
        ):
            if name not in columns:
                batch.add_column(sa.Column(name, type_, nullable=True))
        if _INDEX not in indexes:
            batch.create_index(_INDEX, ["concept_id"])


def downgrade() -> None:
    with op.batch_alter_table(_TABLE) as batch:
        batch.drop_index(_INDEX)
        batch.drop_column("lexicon_version")
        batch.drop_column("form_id")
        batch.drop_column("concept_id")

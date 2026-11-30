"""Scope household data to a space and move photo preferences into space tables."""

import sqlalchemy as sa
from alembic import context, op

from migrations.space_schema_0024 import tables as original_tables

revision = "0025"
down_revision = "0024"
branch_labels = None
depends_on = None

INDEXES = {
    "categories": ("ix_categories_space_sort", "sort_order", "id"),
    "items": ("ix_items_space_status_expiration", "status", "current_expiration_date", "id"),
    "restock_items": ("ix_restock_items_space_status_created", "status", "created_at", "id"),
    "recipes": ("ix_recipes_space_source_title", "source_type", "title", "id"),
    "recipe_favorites": ("ix_recipe_favorites_space_created", "created_at", "id"),
    "recipe_usage_history": ("ix_usage_history_space_recipe_event", "recipe_id", "event_type", "created_at"),
    "recipe_photos": ("ix_recipe_photos_space_recipe_position", "recipe_id", "position", "id"),
    "product_note_photos": ("ix_product_note_photos_space_key_position", "product_key", "position", "id"),
    "meals": ("ix_meals_space_date_slot", "date", "slot", "id"),
    "meal_wishes": ("ix_meal_wishes_space_status_date", "status", "target_date", "id"),
    "activity_log": ("ix_activity_log_space_occurred", "occurred_at", "id"),
    "ai_jobs": ("ix_ai_jobs_space_created", "created_at", "id"),
    "dining_notes": ("ix_dining_notes_space_eaten", "eaten_on", "id"),
    "household_members": ("ix_household_members_space_position", "position", "id"),
}
SCOPED_TABLES = (*[name for name in INDEXES if name != "household_members"],
                 "receipt_item_aliases", "settings", "household_equipment")
NULLABLE_TABLES = {"recipes", "recipe_photos", "activity_log"}
RECIPE_CHILDREN = ("recipe_equipment", "recipe_ingredients", "recipe_steps")
COMPOUND_KEYS = {"settings": "key", "household_equipment": "code"}
NAMING = {
    "pk": "pk_%(table_name)s",
    "uq": "uq_%(table_name)s_%(column_0_name)s",
    "fk": "fk_%(table_name)s_%(column_0_name)s",
}
CHECKS = {
    "recipes": ("ck_recipes_source_space", "(HEX(source_type) = HEX('howtocook')) = (space_id IS NULL)"),
    "recipe_photos": ("ck_recipe_photos_origin_space", "HEX(origin) <> HEX('user') OR space_id IS NOT NULL"),
    "activity_log": ("ck_activity_log_account_space", "(HEX(entity_type) = HEX('account')) = (space_id IS NULL)"),
}


def _sqlite():
    return op.get_context().dialect.name == "sqlite"


def _inspect():
    return None if context.is_offline_mode() else sa.inspect(op.get_bind())


def _batch(name, old=None):
    kwargs = {"copy_from": old} if old is not None else {}
    if _sqlite():
        kwargs["naming_convention"] = NAMING
        if name == "activity_log":
            kwargs["table_kwargs"] = {"sqlite_autoincrement": True}
    return op.batch_alter_table(name, **kwargs)


def _drop_pk(batch, name):
    batch.drop_constraint(f"pk_{name}" if _sqlite() else "PRIMARY", type_="primary")


def _old_slug(inspector):
    if _sqlite():
        return "uq_categories_slug"
    if inspector is not None:
        for entry in inspector.get_unique_constraints("categories"):
            if entry["column_names"] == ["slug"]:
                return entry["name"]
    return "slug"


def _old_child_fk(inspector, name):
    if inspector is not None:
        foreign_key = next(item for item in inspector.get_foreign_keys(name) if item["constrained_columns"] == ["recipe_id"])
        if foreign_key["name"] is not None:
            return foreign_key["name"]
    return f"fk_{name}_recipe_id" if _sqlite() else f"{name}_ibfk_1"


def _legacy_space():
    spaces = sa.table("spaces", sa.column("id", sa.Integer), sa.column("legacy", sa.Boolean))
    return sa.select(spaces.c.id).where(spaces.c.legacy.is_(True)).scalar_subquery()


def _backfill():
    legacy = _legacy_space()
    for name in SCOPED_TABLES:
        table = sa.table(name, sa.column("space_id", sa.Integer))
        extra = []
        if name == "recipes":
            extra.append(sa.literal_column("HEX(source_type) <> HEX('howtocook')"))
        elif name == "recipe_photos":
            extra.append(sa.literal_column(
                "HEX(origin) = HEX('user') OR recipe_id IN (SELECT id FROM recipes WHERE space_id IS NOT NULL)"
            ))
        elif name == "activity_log":
            extra.append(sa.literal_column("entity_type NOT IN ('account', 'space')"))
        op.execute(table.update().where(*extra).values(space_id=legacy))
    activity = sa.table(
        "activity_log", sa.column("space_id", sa.Integer), sa.column("entity_type"), sa.column("entity_id"),
    )
    spaces = sa.table("spaces", sa.column("id", sa.Integer))
    # Space events store numeric IDs as text. Compare numerically so MySQL's
    # connection and column collations do not participate in the lookup.
    owning_space = sa.select(spaces.c.id).where(spaces.c.id == sa.cast(activity.c.entity_id, sa.Integer))
    op.execute(activity.update().where(activity.c.entity_type == "space").values(space_id=owning_space.scalar_subquery()))
    # Historical #192 events whose spaces have already been deleted cannot have a live space owner.
    op.execute(activity.delete().where(activity.c.entity_type == "space", activity.c.space_id.is_(None)))


def _create_photo_preferences():
    op.create_table(
        "recipe_photo_hidden",
        sa.Column("space_id", sa.Integer, sa.ForeignKey("spaces.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("photo_id", sa.Integer, sa.ForeignKey("recipe_photos.id", ondelete="CASCADE"), primary_key=True),
    )
    op.create_index("ix_recipe_photo_hidden_photo_id", "recipe_photo_hidden", ["photo_id"])
    op.create_table(
        "recipe_cover_choices",
        sa.Column("space_id", sa.Integer, sa.ForeignKey("spaces.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("recipe_id", sa.Integer, sa.ForeignKey("recipes.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("photo_id", sa.Integer, sa.ForeignKey("recipe_photos.id", ondelete="CASCADE"), nullable=False),
    )
    op.create_index("ix_recipe_cover_choices_recipe_id", "recipe_cover_choices", ["recipe_id"])
    op.create_index("ix_recipe_cover_choices_photo_id", "recipe_cover_choices", ["photo_id"])


def _copy_photo_preferences():
    photos = sa.table(
        "recipe_photos", sa.column("id"), sa.column("recipe_id"),
        sa.column("is_cover", sa.Boolean), sa.column("hidden", sa.Boolean),
    )
    hidden = sa.table("recipe_photo_hidden", sa.column("space_id"), sa.column("photo_id"))
    covers = sa.table("recipe_cover_choices", sa.column("space_id"), sa.column("recipe_id"), sa.column("photo_id"))
    legacy = _legacy_space()
    op.execute(hidden.insert().from_select(["space_id", "photo_id"],
        sa.select(legacy, photos.c.id).where(photos.c.hidden.is_(True))))
    op.execute(covers.insert().from_select(["space_id", "recipe_id", "photo_id"],
        sa.select(legacy, photos.c.recipe_id, photos.c.id).where(photos.c.is_cover.is_(True))))


def upgrade() -> None:
    inspector = _inspect()
    if inspector is not None and inspector.has_table("recipe_cover_choices"):
        # Revision 0007 can add its single-recipe uniqueness while adopting a current model schema.
        if any(item["name"] == "uq_recipe_favorites_recipe_id"
               for item in inspector.get_unique_constraints("recipe_favorites")):
            with _batch("recipe_favorites") as batch:
                batch.drop_constraint("uq_recipe_favorites_recipe_id", type_="unique")
        return
    offline = original_tables() if inspector is None and _sqlite() else {}
    if "categories" in offline:
        unnamed = next(item for item in offline["categories"].constraints if isinstance(item, sa.UniqueConstraint))
        unnamed.name = "uq_categories_slug"
    for name in (*COMPOUND_KEYS, *RECIPE_CHILDREN):
        if name in offline:
            offline[name].primary_key.name = f"pk_{name}"
            if name in RECIPE_CHILDREN:
                next(iter(offline[name].foreign_key_constraints)).name = f"fk_{name}_recipe_id"
    for name in SCOPED_TABLES:
        op.add_column(name, sa.Column("space_id", sa.Integer))
        if name in offline:
            offline[name].append_column(sa.Column("space_id", sa.Integer))
    op.add_column("ai_jobs", sa.Column("account_id", sa.Integer))
    if "ai_jobs" in offline:
        offline["ai_jobs"].append_column(sa.Column("account_id", sa.Integer))
    _backfill()
    _create_photo_preferences()
    _copy_photo_preferences()

    for name in SCOPED_TABLES:
        with _batch(name, offline.get(name)) as batch:
            if name not in NULLABLE_TABLES:
                batch.alter_column("space_id", existing_type=sa.Integer(), nullable=False)
            batch.create_foreign_key(f"fk_{name}_space", "spaces", ["space_id"], ["id"], ondelete="CASCADE")
            if name in COMPOUND_KEYS:
                _drop_pk(batch, name)
                batch.create_primary_key(f"pk_{name}", ["space_id", COMPOUND_KEYS[name]])
            if name == "categories":
                batch.drop_constraint(_old_slug(inspector), type_="unique")
                batch.create_unique_constraint("uq_categories_space_slug", ["space_id", "slug"])
            elif name == "receipt_item_aliases":
                batch.drop_constraint("uq_receipt_alias_store_raw", type_="unique")
                batch.create_unique_constraint("uq_receipt_alias_space_store_raw", ["space_id", "store_key", "raw_name_normalized"])
            elif name == "recipe_favorites":
                batch.create_index("ix_recipe_favorites_recipe_id", ["recipe_id"])
                batch.drop_constraint("uq_recipe_favorites_recipe_id", type_="unique")
                batch.create_unique_constraint("uq_recipe_favorites_space_recipe", ["space_id", "recipe_id"])
            elif name == "recipe_photos":
                batch.drop_column("is_cover")
                batch.drop_column("hidden")
            elif name == "ai_jobs":
                batch.create_foreign_key("fk_ai_jobs_account", "accounts", ["account_id"], ["id"], ondelete="SET NULL")
            if name in CHECKS:
                batch.create_check_constraint(*CHECKS[name])

    for name in RECIPE_CHILDREN:
        fk_name = _old_child_fk(inspector, name)
        with _batch(name, offline.get(name)) as batch:
            batch.drop_constraint(fk_name, type_="foreignkey")
            batch.create_foreign_key(f"fk_{name}_recipe", "recipes", ["recipe_id"], ["id"], ondelete="CASCADE")
    for name, (index, *columns) in INDEXES.items():
        op.create_index(index, name, ["space_id", *columns])


def downgrade() -> None:
    if context.is_offline_mode():
        raise RuntimeError("0025 downgrade must verify that the database has only one space")
    connection = op.get_bind()
    if connection.scalar(sa.text("SELECT COUNT(*) FROM spaces")) != 1:
        raise RuntimeError("0025 downgrade requires a single space")

    op.add_column("recipe_photos", sa.Column("is_cover", sa.Boolean, nullable=False, server_default="0"))
    op.add_column("recipe_photos", sa.Column("hidden", sa.Boolean, nullable=False, server_default="0"))
    op.execute("UPDATE recipe_photos SET is_cover=1 WHERE id IN (SELECT photo_id FROM recipe_cover_choices)")
    op.execute("UPDATE recipe_photos SET hidden=1 WHERE id IN (SELECT photo_id FROM recipe_photo_hidden)")
    op.drop_table("recipe_cover_choices")
    op.drop_table("recipe_photo_hidden")

    op.drop_index(INDEXES["household_members"][0], table_name="household_members")
    for name in RECIPE_CHILDREN:
        with _batch(name) as batch:
            batch.drop_constraint(f"fk_{name}_recipe", type_="foreignkey")
            batch.create_foreign_key(f"fk_{name}_recipe_id", "recipes", ["recipe_id"], ["id"])
    for name in reversed(SCOPED_TABLES):
        with _batch(name) as batch:
            if name in CHECKS:
                batch.drop_constraint(CHECKS[name][0], type_="check")
            if name in COMPOUND_KEYS:
                _drop_pk(batch, name)
                batch.create_primary_key(f"pk_{name}", [COMPOUND_KEYS[name]])
            if name == "categories":
                batch.drop_constraint("uq_categories_space_slug", type_="unique")
                batch.create_unique_constraint("uq_categories_slug", ["slug"])
            elif name == "receipt_item_aliases":
                batch.drop_constraint("uq_receipt_alias_space_store_raw", type_="unique")
                batch.create_unique_constraint("uq_receipt_alias_store_raw", ["store_key", "raw_name_normalized"])
            elif name == "recipe_favorites":
                batch.drop_constraint("uq_recipe_favorites_space_recipe", type_="unique")
                batch.create_unique_constraint("uq_recipe_favorites_recipe_id", ["recipe_id"])
                batch.drop_index("ix_recipe_favorites_recipe_id")
            elif name == "ai_jobs":
                batch.drop_constraint("fk_ai_jobs_account", type_="foreignkey")
                batch.drop_column("account_id")
            batch.drop_constraint(f"fk_{name}_space", type_="foreignkey")
            if name in INDEXES:
                batch.drop_index(INDEXES[name][0])
            batch.drop_column("space_id")

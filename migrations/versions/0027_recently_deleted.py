"""Track when and by whom recoverable records were deleted."""

import sqlalchemy as sa
from alembic import context, op

from migrations.space_schema_0024 import tables as original_tables

revision = "0027"
down_revision = "0026"
branch_labels = None
depends_on = None

_INDEX_COLUMNS_0026 = {
    "items": ("status_expiration", "status", "current_expiration_date", "id"),
    "restock_items": ("status_created", "status", "created_at", "id"),
    "recipes": ("source_title", "source_type", "title", "id"),
    "meals": ("date_slot", "date", "slot", "id"),
    "dining_notes": ("eaten", "eaten_on", "id"),
}


def _sqlite_tables():
    tables = original_tables()
    for name, (suffix, *columns) in _INDEX_COLUMNS_0026.items():
        table = tables[name]
        table.append_column(sa.Column(
            "space_id", sa.Integer, sa.ForeignKey("spaces.id", name=f"fk_{name}_space", ondelete="CASCADE"),
            nullable=name == "recipes",
        ))
        sa.Index(f"ix_{name}_space_{suffix}", table.c.space_id, *(table.c[key] for key in columns))

    items = tables["items"]
    old_status = next(check for check in items.constraints if check.name == "ck_items_status")
    items.constraints.remove(old_status)
    items.append_constraint(sa.CheckConstraint(
        "HEX(status) IN (HEX('active'), HEX('expiring soon'), HEX('expired'), HEX('consumed'), HEX('moved'))",
        name="ck_items_status",
    ))
    tables["recipes"].append_constraint(sa.CheckConstraint(
        "(HEX(source_type) = HEX('howtocook')) = (space_id IS NULL)", name="ck_recipes_source_space",
    ))
    return tables


def upgrade() -> None:
    dialect = op.get_context().dialect.name
    inspector = None if context.is_offline_mode() else sa.inspect(op.get_bind())
    offline = _sqlite_tables() if dialect == "sqlite" and inspector is None else {}
    for table in _INDEX_COLUMNS_0026:
        if inspector is not None and {"deleted_at", "deleted_by_member_id"} <= {
            column["name"] for column in inspector.get_columns(table)
        }:
            # Supports adopting a current schema and retrying after a
            # previous MySQL ALTER succeeded on this table.
            continue
        fk = f"fk_{table}_deleted_by"
        index = f"ix_{table}_deleted_at"
        if dialect == "mysql":
            op.execute(
                f"ALTER TABLE {table} ADD COLUMN deleted_at DATETIME NULL, "
                "ADD COLUMN deleted_by_member_id INTEGER NULL, "
                f"ADD CONSTRAINT {fk} FOREIGN KEY (deleted_by_member_id) "
                "REFERENCES household_members (id) ON DELETE SET NULL, "
                f"ADD INDEX {index} (deleted_at)"
            )
        else:
            with op.batch_alter_table(table, copy_from=offline.get(table), recreate="always") as batch:
                batch.add_column(sa.Column("deleted_at", sa.DateTime))
                batch.add_column(sa.Column("deleted_by_member_id", sa.Integer))
                batch.create_foreign_key(fk, "household_members", ["deleted_by_member_id"], ["id"], ondelete="SET NULL")
                batch.create_index(index, ["deleted_at"])


def downgrade() -> None:
    if context.is_offline_mode():
        raise RuntimeError("0027 downgrade must verify that recently deleted is empty")
    connection = op.get_bind()
    counts = {}
    for name in _INDEX_COLUMNS_0026:
        table = sa.table(name, sa.column("deleted_at", sa.DateTime))
        counts[name] = connection.scalar(
            sa.select(sa.func.count()).select_from(table).where(table.c.deleted_at.is_not(None)),
        )
    if any(counts.values()):
        summary = ", ".join(f"{name}: {count}" for name, count in counts.items())
        raise RuntimeError(
            f"0027 downgrade requires an empty trash ({summary}). "
            "Restore these records or wait for the cleanup job before downgrading."
        )

    dialect = op.get_context().dialect.name
    for table in reversed(_INDEX_COLUMNS_0026):
        fk = f"fk_{table}_deleted_by"
        index = f"ix_{table}_deleted_at"
        if dialect == "mysql":
            op.execute(
                f"ALTER TABLE {table} DROP FOREIGN KEY {fk}, DROP INDEX {index}, "
                "DROP COLUMN deleted_by_member_id, DROP COLUMN deleted_at"
            )
        else:
            with op.batch_alter_table(table) as batch:
                batch.drop_index(index)
                batch.drop_constraint(fk, type_="foreignkey")
                batch.drop_column("deleted_by_member_id")
                batch.drop_column("deleted_at")

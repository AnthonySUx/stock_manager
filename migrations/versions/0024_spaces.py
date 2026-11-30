"""Create spaces and attach legacy and personal memberships."""

import sqlalchemy as sa
from alembic import context, op

revision = "0024"
down_revision = "0023"
branch_labels = None
depends_on = None

_MEMBER_TABLE = "household_members"
_DEFAULT_COLOR = "#007AFF"


def _member_table_for_sql(*, constrained):
    metadata = sa.MetaData()
    for name in ("spaces", "accounts"):
        sa.Table(name, metadata, sa.Column("id", sa.Integer, primary_key=True))
    table = sa.Table(
        _MEMBER_TABLE, metadata,
        sa.Column("id", sa.Integer, primary_key=True),
        sa.Column("name", sa.String(100 if constrained else 30), nullable=False),
        sa.Column("color", sa.String(7), nullable=False),
        sa.Column("position", sa.Integer, nullable=False),
        sa.Column("pin_hash", sa.String(128)),
        sa.Column("created_at", sa.DateTime, nullable=False, server_default=sa.func.now()),
        sa.Column("updated_at", sa.DateTime, nullable=False, server_default=sa.func.now()),
        sa.Column("archived_at", sa.DateTime),
        sa.Column("space_id", sa.Integer, nullable=not constrained),
        sa.Column("account_id", sa.Integer),
        sa.Column("joined_at", sa.DateTime),
    )
    if constrained:
        table.append_constraint(sa.ForeignKeyConstraint(
            ["space_id"], ["spaces.id"], name="fk_members_space", ondelete="CASCADE",
        ))
        table.append_constraint(sa.ForeignKeyConstraint(
            ["account_id"], ["accounts.id"], name="fk_members_account", ondelete="SET NULL",
        ))
        table.append_constraint(sa.UniqueConstraint("space_id", "account_id", name="uq_household_members_space_account"))
        sa.Index("ix_household_members_account_id", table.c.account_id)
    return table


def _copy_from(*, constrained):
    if context.is_offline_mode() and op.get_context().dialect.name == "sqlite":
        return _member_table_for_sql(constrained=constrained)
    return None


def _backfill():
    spaces = sa.table(
        "spaces", sa.column("id", sa.Integer), sa.column("kind", sa.String), sa.column("name", sa.String),
        sa.column("legacy", sa.Boolean), sa.column("created_by_account_id", sa.Integer),
    )
    members = sa.table(
        _MEMBER_TABLE, sa.column("id", sa.Integer), sa.column("space_id", sa.Integer),
        sa.column("account_id", sa.Integer), sa.column("joined_at", sa.DateTime), sa.column("name", sa.String),
        sa.column("color", sa.String), sa.column("position", sa.Integer),
    )
    accounts = sa.table(
        "accounts", sa.column("id", sa.Integer), sa.column("display_name", sa.String), sa.column("created_at", sa.DateTime),
    )
    legacy_id = sa.select(spaces.c.id).where(spaces.c.legacy.is_(True)).scalar_subquery()
    op.execute(spaces.insert().from_select(
        ["kind", "name", "legacy"],
        sa.select(sa.literal("shared"), sa.literal("我家"), sa.true()).where(legacy_id.is_(None)),
    ))
    op.execute(members.update().where(members.c.space_id.is_(None)).values(space_id=legacy_id))
    existing_personal = sa.select(spaces.c.id).where(
        spaces.c.kind == "personal", spaces.c.created_by_account_id == accounts.c.id,
    ).exists()
    op.execute(spaces.insert().from_select(
        ["kind", "name", "created_by_account_id"],
        sa.select(sa.literal("personal"), accounts.c.display_name, accounts.c.id).where(~existing_personal),
    ))
    # On a normal upgrade all personal spaces are new. The outer join also
    # preserves personal memberships when adopting an existing model schema.
    missing_members = spaces.join(accounts, spaces.c.created_by_account_id == accounts.c.id).outerjoin(
        members, sa.and_(members.c.space_id == spaces.c.id, members.c.account_id == accounts.c.id),
    )
    op.execute(members.insert().from_select(
        ["space_id", "account_id", "joined_at", "name", "color", "position"],
        sa.select(
            spaces.c.id, accounts.c.id, accounts.c.created_at, accounts.c.display_name,
            sa.literal(_DEFAULT_COLOR), sa.literal(0),
        ).select_from(missing_members).where(spaces.c.kind == "personal", members.c.id.is_(None)),
    ))


def upgrade() -> None:
    inspector = None if context.is_offline_mode() else sa.inspect(op.get_bind())
    if inspector is None or not inspector.has_table("spaces"):
        op.create_table(
            "spaces",
            sa.Column("id", sa.Integer, primary_key=True),
            sa.Column("kind", sa.String(8), nullable=False),
            sa.Column("name", sa.String(100), nullable=False),
            sa.Column("legacy", sa.Boolean, unique=True),
            sa.Column("created_by_account_id", sa.Integer, sa.ForeignKey("accounts.id", ondelete="SET NULL")),
            sa.Column("remover_account_id", sa.Integer, sa.ForeignKey("accounts.id", ondelete="SET NULL")),
            sa.Column("created_at", sa.DateTime, nullable=False, server_default=sa.func.now()),
            sa.Column("updated_at", sa.DateTime, nullable=False, server_default=sa.func.now()),
            sa.CheckConstraint("kind IN ('personal', 'shared')", name="ck_spaces_kind"),
            sa.CheckConstraint("legacy IS NULL OR legacy = 1", name="ck_spaces_legacy"),
            sqlite_autoincrement=True,
        )
        op.create_index("ix_spaces_created_by_account_id", "spaces", ["created_by_account_id"])
    if inspector is None or not inspector.has_table("space_invites"):
        op.create_table(
            "space_invites",
            sa.Column("id", sa.Integer, primary_key=True),
            sa.Column("space_id", sa.Integer, sa.ForeignKey("spaces.id", ondelete="CASCADE"), nullable=False),
            sa.Column("code_hash", sa.String(64), unique=True, nullable=False),
            sa.Column("expires_at", sa.DateTime, nullable=False),
            sa.Column("used_at", sa.DateTime),
        )
        op.create_index("ix_space_invites_space_id", "space_invites", ["space_id"])

    has_space_id = inspector is not None and "space_id" in {
        column["name"] for column in inspector.get_columns(_MEMBER_TABLE)
    }
    if not has_space_id:
        op.add_column(_MEMBER_TABLE, sa.Column("space_id", sa.Integer))
        op.add_column(_MEMBER_TABLE, sa.Column("account_id", sa.Integer))
        op.add_column(_MEMBER_TABLE, sa.Column("joined_at", sa.DateTime))
        with op.batch_alter_table(_MEMBER_TABLE, copy_from=_copy_from(constrained=False)) as batch:
            batch.alter_column("name", existing_type=sa.String(30), type_=sa.String(100), existing_nullable=False)
    _backfill()
    if not has_space_id:
        if op.get_context().dialect.name == "sqlite":
            copy = _copy_from(constrained=False)
            if copy is not None:
                copy.c.name.type = sa.String(100)
        else:
            copy = None
        with op.batch_alter_table(_MEMBER_TABLE, copy_from=copy) as batch:
            batch.alter_column("space_id", existing_type=sa.Integer(), nullable=False)
            batch.create_foreign_key("fk_members_space", "spaces", ["space_id"], ["id"], ondelete="CASCADE")
            batch.create_foreign_key("fk_members_account", "accounts", ["account_id"], ["id"], ondelete="SET NULL")
            batch.create_unique_constraint("uq_household_members_space_account", ["space_id", "account_id"])
            batch.create_index("ix_household_members_account_id", ["account_id"])


def downgrade() -> None:
    op.execute("DELETE FROM household_members WHERE space_id NOT IN (SELECT id FROM spaces WHERE legacy = 1)")
    op.execute("DELETE FROM activity_log WHERE entity_type = 'space'")
    with op.batch_alter_table(_MEMBER_TABLE, copy_from=_copy_from(constrained=True)) as batch:
        batch.drop_index("ix_household_members_account_id")
        batch.drop_constraint("uq_household_members_space_account", type_="unique")
        batch.drop_constraint("fk_members_account", type_="foreignkey")
        batch.drop_constraint("fk_members_space", type_="foreignkey")
        batch.drop_column("joined_at")
        batch.drop_column("account_id")
        batch.drop_column("space_id")
        batch.alter_column("name", existing_type=sa.String(100), type_=sa.String(30), existing_nullable=False)
    op.drop_table("space_invites")
    op.drop_table("spaces")

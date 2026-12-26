"""SQLAlchemy ORM models for Stock Manager."""

from datetime import datetime, timezone
from decimal import Decimal

from sqlalchemy import (
    CheckConstraint,
    Column,
    Boolean,
    Date,
    DateTime,
    ForeignKey,
    Index,
    JSON,
    Integer,
    Numeric,
    String,
    Text,
    UniqueConstraint,
    func,
)
from sqlalchemy.dialects.mysql import DATETIME
from sqlalchemy.ext.compiler import compiles
from sqlalchemy.sql.functions import FunctionElement
from sqlalchemy.orm import DeclarativeBase, declared_attr, relationship


def utcnow() -> datetime:
    """Current UTC time as a naive datetime (#49).

    The DateTime columns are timezone-naive and every stored value is UTC, so
    the timezone is dropped after reading the clock in UTC. Replaces the
    deprecated datetime.utcnow().
    """
    return datetime.now(timezone.utc).replace(tzinfo=None)


class _RecipeTimestamp(FunctionElement):
    type = DateTime()
    inherit_cache = True


@compiles(_RecipeTimestamp)
def _recipe_timestamp(element, compiler, **kwargs):
    return "CURRENT_TIMESTAMP"


@compiles(_RecipeTimestamp, "mysql")
def _mysql_recipe_timestamp(element, compiler, **kwargs):
    return "CURRENT_TIMESTAMP(6)"


class Base(DeclarativeBase):
    pass


class Trashable:
    deleted_at = Column(DateTime, index=True)

    @declared_attr
    def deleted_by_member_id(cls):
        return Column(Integer, ForeignKey(
            "household_members.id", name=f"fk_{cls.__tablename__}_deleted_by", ondelete="SET NULL",
        ))


class Account(Base):
    __tablename__ = "accounts"
    __table_args__ = {"sqlite_autoincrement": True}

    id = Column(Integer, primary_key=True)
    email = Column(String(254), unique=True, nullable=False)
    display_name = Column(String(100), nullable=False)
    ui_locale = Column(String(5), nullable=False)
    client_salt = Column(String(22), nullable=False)
    client_iterations = Column(Integer, nullable=False)
    auth_hash = Column(String(100), nullable=False)
    email_verified_at = Column(DateTime)
    created_at = Column(DateTime, nullable=False, default=utcnow, server_default=func.now())


class Space(Base):
    __tablename__ = "spaces"
    __table_args__ = (
        CheckConstraint("kind IN ('personal', 'shared')", name="ck_spaces_kind"),
        CheckConstraint("legacy IS NULL OR legacy = 1", name="ck_spaces_legacy"),
        {"sqlite_autoincrement": True},
    )

    id = Column(Integer, primary_key=True)
    kind = Column(String(8), nullable=False)
    name = Column(String(100), nullable=False)
    legacy = Column(Boolean, unique=True)
    created_by_account_id = Column(Integer, ForeignKey("accounts.id", ondelete="SET NULL"), index=True)
    remover_account_id = Column(Integer, ForeignKey("accounts.id", ondelete="SET NULL"))
    created_at = Column(DateTime, nullable=False, default=utcnow, server_default=func.now())
    updated_at = Column(DateTime, nullable=False, default=utcnow, server_default=func.now(), onupdate=utcnow)


class WriteReceipt(Base):
    __tablename__ = "write_receipts"
    __table_args__ = (
        UniqueConstraint("space_id", "request_key", name="uq_write_receipts_space_key"),
    )

    id = Column(String(36), primary_key=True)
    space_id = Column(Integer, ForeignKey("spaces.id", ondelete="CASCADE"), nullable=False)
    account_id = Column(Integer, ForeignKey("accounts.id", ondelete="CASCADE"), index=True)
    request_key = Column(String(36), nullable=False)
    fingerprint = Column(String(64), nullable=False)
    status_code = Column(Integer)
    response_json = Column(JSON(none_as_null=True))
    created_at = Column(DateTime, nullable=False, default=utcnow, index=True)


class SpaceInvite(Base):
    __tablename__ = "space_invites"

    id = Column(Integer, primary_key=True)
    space_id = Column(Integer, ForeignKey("spaces.id", ondelete="CASCADE"), nullable=False, index=True)
    code_hash = Column(String(64), unique=True, nullable=False)
    expires_at = Column(DateTime, nullable=False)
    used_at = Column(DateTime)


class AccountSession(Base):
    __tablename__ = "account_sessions"
    __table_args__ = {"sqlite_autoincrement": True}

    id = Column(Integer, primary_key=True)
    account_id = Column(Integer, ForeignKey("accounts.id", ondelete="CASCADE"), nullable=False, index=True)
    token_hash = Column(String(64), unique=True, nullable=False)
    device_name = Column(String(100), nullable=False)
    created_at = Column(DateTime, nullable=False, default=utcnow, server_default=func.now())
    last_used_at = Column(DateTime, nullable=False, default=utcnow, index=True)


class EmailCode(Base):
    __tablename__ = "email_codes"
    __table_args__ = (
        CheckConstraint("purpose IN ('register', 'reset', 'change_email')", name="ck_email_codes_purpose"),
        Index("ix_email_codes_email_purpose_used", "email", "purpose", "used_at"),
        Index("ix_email_codes_account_purpose_used", "account_id", "purpose", "used_at"),
    )

    id = Column(String(36), primary_key=True)
    purpose = Column(String(16), nullable=False)
    email = Column(String(254), nullable=False)
    account_id = Column(Integer, ForeignKey("accounts.id", ondelete="CASCADE"))
    code_hash = Column(String(64), nullable=False)
    attempts = Column(Integer, nullable=False, default=0, server_default="0")
    expires_at = Column(DateTime, nullable=False, index=True)
    used_at = Column(DateTime)


# ─── Categories ──────────────────────────────────────────────────


class Category(Base):
    """Inventory category taxonomy. Max 2 levels: top-level and subcategory."""
    __tablename__ = "categories"

    space_id = Column(Integer, ForeignKey("spaces.id", ondelete="CASCADE"), nullable=False)

    __table_args__ = (
        Index("ix_categories_space_sort", "space_id", "sort_order", "id"),
        UniqueConstraint("space_id", "slug", name="uq_categories_space_slug"),
    )

    id = Column(Integer, primary_key=True, autoincrement=True)
    name = Column(String(100), nullable=False)
    slug = Column(String(100), nullable=False)
    parent_id = Column(Integer, ForeignKey("categories.id"), nullable=True)
    recipe_usage = Column(String(20), nullable=False, default="never", server_default="never")
    default_shelf_life_days = Column(Integer, nullable=True)
    is_system = Column(Boolean, nullable=False, default=False, server_default="0")
    sort_order = Column(Integer, nullable=False, default=0, server_default="0")
    created_at = Column(DateTime, nullable=False, default=utcnow, server_default=func.now())
    updated_at = Column(DateTime, nullable=False, default=utcnow, server_default=func.now(), onupdate=utcnow)

    parent = relationship("Category", remote_side="Category.id", back_populates="children")
    children = relationship("Category", back_populates="parent")



class ReceiptItemAlias(Base):
    """The latest confirmation for a normalized receipt line at one store."""

    __tablename__ = "receipt_item_aliases"

    space_id = Column(Integer, ForeignKey("spaces.id", ondelete="CASCADE"), nullable=False)
    __table_args__ = (
        UniqueConstraint("space_id", "store_key", "raw_name_normalized", name="uq_receipt_alias_space_store_raw"),
        {"mysql_charset": "utf8mb4", "mysql_collate": "utf8mb4_bin"},
    )

    id = Column(Integer, primary_key=True, autoincrement=True)
    store_key = Column(String(255), nullable=False)
    store_name = Column(String(255), nullable=True)
    raw_name_normalized = Column(String(255), nullable=False)
    raw_name_original = Column(String(255), nullable=False)
    confirmed_item_name = Column(String(255), nullable=False)
    confirmed_label = Column(String(100), nullable=True)
    confirmed_category_id = Column(Integer, ForeignKey("categories.id", ondelete="SET NULL"), nullable=True)
    confirmed_quantity_unit = Column(String(50), nullable=False)
    confirmed_location = Column(String(100), nullable=False)
    specificity = Column(String(32), nullable=False, server_default="unknown")
    alias_mode = Column(String(8), nullable=False, server_default="suggest")
    confirmed_count = Column(Integer, nullable=False, server_default="0")
    distinct_confirmed_names_count = Column(Integer, nullable=False, server_default="0")
    last_confirmed_at = Column(DateTime, nullable=False)
    created_at = Column(DateTime, nullable=False, default=utcnow, server_default=func.now())
    updated_at = Column(DateTime, nullable=False, default=utcnow, server_default=func.now(), onupdate=utcnow)

    names = relationship("ReceiptAliasName")


class ReceiptAliasName(Base):
    """Frequency of a confirmed name within one receipt alias."""

    __tablename__ = "receipt_alias_names"
    __table_args__ = {"mysql_charset": "utf8mb4", "mysql_collate": "utf8mb4_bin"}

    alias_id = Column(Integer, ForeignKey("receipt_item_aliases.id", ondelete="CASCADE"), primary_key=True)
    confirmed_item_name = Column(String(255), primary_key=True)
    count = Column(Integer, nullable=False, server_default="0")


class HouseholdMember(Base):
    __tablename__ = "household_members"
    __table_args__ = (
        Index("ix_household_members_space_position", "space_id", "position", "id"),
        UniqueConstraint("space_id", "account_id", name="uq_household_members_space_account"),
        Index("ix_household_members_account_id", "account_id"),
    )

    id = Column(Integer, primary_key=True, autoincrement=True)
    space_id = Column(Integer, ForeignKey("spaces.id", name="fk_members_space", ondelete="CASCADE"), nullable=False)
    account_id = Column(Integer, ForeignKey("accounts.id", name="fk_members_account", ondelete="SET NULL"))
    joined_at = Column(DateTime)
    name = Column(String(100), nullable=False)
    color = Column(String(7), nullable=False)
    position = Column(Integer, nullable=False)
    pin_hash = Column(String(128), nullable=True)
    created_at = Column(DateTime, nullable=False, default=utcnow, server_default=func.now())
    updated_at = Column(DateTime, nullable=False, default=utcnow, server_default=func.now(), onupdate=utcnow)
    archived_at = Column(DateTime, nullable=True)

    @property
    def archived(self) -> bool:
        return self.archived_at is not None

    @property
    def has_pin(self) -> bool:
        return self.pin_hash is not None


class Item(Trashable, Base):
    __tablename__ = "items"

    space_id = Column(Integer, ForeignKey("spaces.id", ondelete="CASCADE"), nullable=False)
    __table_args__ = (
        Index("ix_items_space_status_expiration", "space_id", "status", "current_expiration_date", "id"),
        # Compare exact bytes even with a case-insensitive MySQL collation.
        CheckConstraint(
            "HEX(status) IN (HEX('active'), HEX('expiring soon'), HEX('expired'), HEX('consumed'), HEX('moved'))",
            name="ck_items_status",
        ),
        Index("ix_items_status", "status"),
    )

    id = Column(Integer, primary_key=True, autoincrement=True)
    created_by_member_id = Column(
        Integer, ForeignKey("household_members.id", name="fk_items_created_by_member_id", ondelete="SET NULL"),
    )
    created_by = relationship("HouseholdMember", foreign_keys=[created_by_member_id], lazy="selectin")
    name = Column(String(255), nullable=False)
    label = Column(String(100), nullable=True)
    category_id = Column(Integer, ForeignKey("categories.id"), nullable=False)
    owner = Column(String(100), nullable=False)
    owner_member_id = Column(
        Integer, ForeignKey("household_members.id", name="fk_items_owner_member_id", ondelete="SET NULL"),
        nullable=True, index=True,
    )
    purchase_date = Column(String(10), nullable=False)
    quantity_value = Column(Numeric(12, 3), nullable=False)
    daily_usage = Column(Numeric(12, 3))
    low_stock_days = Column(Integer)
    restock_quantity = Column(Numeric(12, 3))
    plan_priority = Column(Boolean, nullable=False, default=False, server_default="0")
    quantity_unit = Column(String(50), nullable=False)
    location = Column(String(100), nullable=False)
    unopened_expiration_date = Column(String(10), nullable=False)
    opened_expiration_date = Column(String(10), nullable=True)
    opened_date = Column(String(10), nullable=True)
    current_expiration_date = Column(String(10), nullable=False)
    status = Column(
        String(20),
        nullable=False,
        default="active",
    )
    notes = Column(Text, nullable=True)
    created_at = Column(
        DateTime,
        nullable=False,
        default=utcnow,
        server_default=func.now(),
    )
    updated_at = Column(
        DateTime,
        nullable=False,
        default=utcnow,
        server_default=func.now(),
        onupdate=utcnow,
    )

    # Relationship
    category = relationship("Category")
    owner_member = relationship("HouseholdMember", foreign_keys=[owner_member_id])
    # 只读：删除库存时由数据库外键清理，写入走 stock_hold_services。
    holds = relationship("StockHold", viewonly=True, order_by="StockHold.id")

    @property
    def display_owner(self) -> str:
        return self.owner_member.name if self.owner_member is not None else self.owner

    @property
    def active_holds(self) -> list["StockHold"]:
        """没过期、单位也没变过的「正在用」记录。"""
        now = utcnow()
        return [hold for hold in self.holds if hold.expires_at > now and hold.quantity_unit == self.quantity_unit]

    @property
    def in_use(self) -> list[dict]:
        """每次做饭合成一条：同一次做饭里几道菜用同一份库存时相加。"""
        cooks = {}
        for hold in self.active_holds:
            entry = cooks.setdefault(hold.cook_id, {
                "cook_id": hold.cook_id, "member_id": hold.member_id, "member": hold.member,
                "quantity": Decimal(0), "expires_at": hold.expires_at,
            })
            entry["quantity"] += hold.quantity
        return list(cooks.values())


class StockHold(Base):
    """做饭时「正在用」的用量（#282）。只是提示，不改库存数量，也不拦任何操作。"""

    __tablename__ = "stock_holds"
    __table_args__ = (
        UniqueConstraint("space_id", "cook_id", "dish_index", "item_id", name="uq_stock_holds_cook_dish_item"),
    )

    id = Column(Integer, primary_key=True)
    space_id = Column(Integer, ForeignKey("spaces.id", ondelete="CASCADE"), nullable=False)
    # 由 app 生成，一次做饭一个。
    cook_id = Column(String(36), nullable=False)
    # 这次做饭里的第几道：同一道菜出现两次时分开记。
    dish_index = Column(Integer, nullable=False)
    item_id = Column(Integer, ForeignKey("items.id", ondelete="CASCADE"), nullable=False, index=True)
    recipe_id = Column(Integer, ForeignKey("recipes.id", ondelete="SET NULL"))
    meal_id = Column(Integer, ForeignKey("meals.id", ondelete="SET NULL"))
    member_id = Column(Integer, ForeignKey("household_members.id", ondelete="SET NULL"))
    quantity = Column(Numeric(12, 3), nullable=False)
    # 记下当时的单位，库存改了单位后这条提示不再算数。
    quantity_unit = Column(String(50), nullable=False)
    created_at = Column(DateTime, nullable=False, default=utcnow)
    expires_at = Column(DateTime, nullable=False, index=True)

    member = relationship("HouseholdMember", lazy="selectin")


class RestockItem(Trashable, Base):
    __tablename__ = "restock_items"

    space_id = Column(Integer, ForeignKey("spaces.id", ondelete="CASCADE"), nullable=False)
    __table_args__ = (
        Index("ix_restock_items_space_status_created", "space_id", "status", "created_at", "id"),
        CheckConstraint("HEX(status) IN (HEX('pending'), HEX('done'))", name="ck_restock_items_status"),
        Index("ix_restock_items_status", "status"),
    )

    id = Column(Integer, primary_key=True, autoincrement=True)
    created_by_member_id = Column(
        Integer, ForeignKey("household_members.id", name="fk_restock_items_created_by_member_id", ondelete="SET NULL"),
    )
    created_by = relationship("HouseholdMember", foreign_keys=[created_by_member_id], lazy="selectin")
    concept_id = Column(String(64), nullable=True)
    name = Column(String(255), nullable=False)
    label = Column(String(100), nullable=True)
    category_id = Column(Integer, ForeignKey("categories.id"), nullable=True)
    quantity_value = Column(Numeric(12, 3), nullable=True)
    quantity_unit = Column(String(50), nullable=True)
    unit_source = Column(String(16), nullable=True)
    source_item_id = Column(Integer, ForeignKey("items.id"), nullable=True)
    status = Column(
        String(20),
        nullable=False,
        default="pending",
    )
    notes = Column(Text, nullable=True)
    created_at = Column(
        DateTime,
        nullable=False,
        default=utcnow,
        server_default=func.now(),
    )
    done_at = Column(DateTime, nullable=True)
    # Set while shopping when the item is in the cart; not stocked yet (#22).
    shopping_checked_at = Column(DateTime, nullable=True)
    needed_now_at = Column(DateTime, nullable=True)
    updated_at = Column(
        DateTime, nullable=False, default=utcnow, server_default=func.now(), onupdate=utcnow,
    )

    # Relationships
    category = relationship("Category")
    source_item = relationship("Item", backref="restock_items")


class Setting(Base):
    __tablename__ = "settings"

    space_id = Column(Integer, ForeignKey("spaces.id", ondelete="CASCADE"), primary_key=True)

    key = Column(String(100), primary_key=True)
    value = Column(String(255), nullable=False)
    updated_at = Column(
        DateTime,
        nullable=False,
        default=utcnow,
        server_default=func.now(),
        onupdate=utcnow,
    )


# ─── Recipe Models ────────────────────────────────────────────────


class Recipe(Trashable, Base):
    """Recipe from HowToCook, user-created, or saved AI recommendations."""
    __tablename__ = "recipes"

    space_id = Column(Integer, ForeignKey("spaces.id", ondelete="CASCADE"), nullable=True)
    __table_args__ = (
        Index("ix_recipes_space_source_title", "space_id", "source_type", "title", "id"),
        Index("ix_recipes_source_type", "source_type"),
        CheckConstraint("(HEX(source_type) = HEX('howtocook')) = (space_id IS NULL)", name="ck_recipes_source_space"),
    )

    id = Column(Integer, primary_key=True, autoincrement=True)
    created_by_member_id = Column(
        Integer, ForeignKey("household_members.id", name="fk_recipes_created_by_member_id", ondelete="SET NULL"),
    )
    created_by = relationship("HouseholdMember", foreign_keys=[created_by_member_id], lazy="selectin")
    source_type = Column(String(20), nullable=False, default="howtocook")
    source_name = Column(String(100), nullable=False, default="HowToCook")
    source_url = Column(String(500), nullable=True)
    source_path = Column(String(500), nullable=True)
    source_sha256 = Column(String(64), nullable=True)
    license_name = Column(String(100), nullable=True, default="The Unlicense")
    title = Column(String(255), nullable=False)
    category = Column(String(100), nullable=True)
    description = Column(Text, nullable=True)
    difficulty = Column(String(50), nullable=True)
    servings = Column(String(50), nullable=True)
    cook_time_minutes = Column(Integer, nullable=True)
    raw_markdown = Column(Text, nullable=True)
    is_user_created = Column(Boolean, nullable=False, default=False)
    base_recipe_id = Column(Integer, ForeignKey("recipes.id"), nullable=True)
    created_at = Column(DateTime, nullable=False, default=utcnow, server_default=func.now())
    updated_at = Column(
        DateTime().with_variant(DATETIME(fsp=6), "mysql"),
        nullable=False, default=utcnow, server_default=_RecipeTimestamp(), onupdate=utcnow,
    )

    ingredients = relationship("RecipeIngredient", back_populates="recipe", cascade="all, delete-orphan")
    steps = relationship("RecipeStep", back_populates="recipe", cascade="all, delete-orphan", order_by="RecipeStep.step_number")
    base_recipe = relationship("Recipe", remote_side="Recipe.id", backref="forks")


class RecipeTranslation(Base):
    __tablename__ = "recipe_translations"

    recipe_id = Column(Integer, ForeignKey("recipes.id", ondelete="CASCADE"), primary_key=True)
    locale = Column(String(5), primary_key=True)
    title = Column(String(255), nullable=False)
    steps = Column(JSON, nullable=False)
    ingredients = Column(JSON, nullable=False)
    source_sha256 = Column(String(64), nullable=False)
    translator = Column(String(120), nullable=False)
    reviewed = Column(Boolean, nullable=False)
    lexicon_version = Column(Integer, nullable=False)
    updated_at = Column(DateTime, nullable=False, default=utcnow, onupdate=utcnow, server_default=func.now())


class HouseholdEquipment(Base):
    __tablename__ = "household_equipment"

    space_id = Column(Integer, ForeignKey("spaces.id", ondelete="CASCADE"), primary_key=True)

    code = Column(String(32), primary_key=True)
    created_at = Column(DateTime, nullable=False, server_default=func.now())


class RecipeEquipment(Base):
    __tablename__ = "recipe_equipment"
    __table_args__ = (
        UniqueConstraint(
            "recipe_id", "group_index", "equipment_code", name="uq_recipe_equipment_group_code",
        ),
        Index("ix_recipe_equipment_recipe_id", "recipe_id"),
    )

    id = Column(Integer, primary_key=True)
    recipe_id = Column(Integer, ForeignKey("recipes.id", ondelete="CASCADE"), nullable=False)
    group_index = Column(Integer, nullable=False)
    equipment_code = Column(String(32), nullable=False)


class RecipeIngredient(Base):
    """Ingredient entry for a recipe."""
    __tablename__ = "recipe_ingredients"

    id = Column(Integer, primary_key=True, autoincrement=True)
    recipe_id = Column(Integer, ForeignKey("recipes.id", ondelete="CASCADE"), nullable=False)
    ingredient_name = Column(String(255), nullable=False)
    normalized_name = Column(String(255), nullable=True)
    concept_id = Column(String(64), nullable=True, index=True)
    form_id = Column(String(64), nullable=True)
    lexicon_version = Column(Integer, nullable=True)
    quantity = Column(String(100), nullable=True)
    unit = Column(String(50), nullable=True)
    is_optional = Column(Boolean, nullable=False, default=False)
    is_seasoning = Column(Boolean, nullable=False, default=False)
    sort_order = Column(Integer, nullable=False, default=0)

    recipe = relationship("Recipe", back_populates="ingredients")


class RecipeStep(Base):
    """Step in a recipe."""
    __tablename__ = "recipe_steps"

    id = Column(Integer, primary_key=True, autoincrement=True)
    recipe_id = Column(Integer, ForeignKey("recipes.id", ondelete="CASCADE"), nullable=False)
    step_number = Column(Integer, nullable=False)
    instruction = Column(Text, nullable=False)

    recipe = relationship("Recipe", back_populates="steps")


class RecipeFavorite(Base):
    """User's favorite recipes."""
    __tablename__ = "recipe_favorites"

    space_id = Column(Integer, ForeignKey("spaces.id", ondelete="CASCADE"), nullable=False)
    __table_args__ = (
        Index("ix_recipe_favorites_recipe_id", "recipe_id"),
        Index("ix_recipe_favorites_space_created", "space_id", "created_at", "id"),
        UniqueConstraint("space_id", "recipe_id", name="uq_recipe_favorites_space_recipe"),
    )

    id = Column(Integer, primary_key=True, autoincrement=True)
    recipe_id = Column(Integer, ForeignKey("recipes.id"), nullable=False)
    created_at = Column(DateTime, nullable=False, default=utcnow, server_default=func.now())
    note = Column(String(500), nullable=True)

    recipe = relationship("Recipe")


class Meal(Trashable, Base):
    __tablename__ = "meals"

    space_id = Column(Integer, ForeignKey("spaces.id", ondelete="CASCADE"), nullable=False)
    __table_args__ = (
        Index("ix_meals_space_date_slot", "space_id", "date", "slot", "id"),
        CheckConstraint(
            "HEX(slot) IN (HEX('breakfast'), HEX('lunch'), HEX('afternoon_tea'), "
            "HEX('dinner'), HEX('late_night'))", name="ck_meals_slot",
        ),
        CheckConstraint(
            "HEX(status) IN (HEX('planned'), HEX('done'), HEX('skipped'))", name="ck_meals_status",
        ),
    )

    id = Column(Integer, primary_key=True)
    date = Column(Date, nullable=False, index=True)
    slot = Column(String(20), nullable=False)
    status = Column(String(10), nullable=False, default="planned", server_default="planned")
    note = Column(String(200), nullable=True)
    created_by_member_id = Column(Integer, ForeignKey("household_members.id", ondelete="SET NULL"))
    created_at = Column(DateTime, nullable=False, default=utcnow, server_default=func.now())
    updated_at = Column(DateTime, nullable=False, default=utcnow, server_default=func.now(), onupdate=utcnow)

    entries = relationship(
        "MealEntry", order_by="(MealEntry.position, MealEntry.id)",
        back_populates="meal", cascade="all, delete-orphan", passive_deletes=True,
    )


class MealEntry(Base):
    __tablename__ = "meal_entries"
    __table_args__ = (
        CheckConstraint("(recipe_id IS NULL) <> (text IS NULL)", name="ck_meal_entries_content"),
    )

    id = Column(Integer, primary_key=True)
    meal_id = Column(Integer, ForeignKey("meals.id", ondelete="CASCADE"), nullable=False, index=True)
    position = Column(Integer, nullable=False)
    recipe_id = Column(Integer, ForeignKey("recipes.id", ondelete="RESTRICT"), index=True)
    text = Column(String(100), nullable=True)

    meal = relationship("Meal", back_populates="entries")
    recipe = relationship("Recipe")
    votes = relationship(
        "MealEntryVote", order_by="MealEntryVote.member_id",
        cascade="all, delete-orphan", passive_deletes=True,
    )

    @property
    def title(self) -> str:
        return self.recipe.title if self.recipe is not None else self.text


class MealWish(Base):
    __tablename__ = "meal_wishes"

    space_id = Column(Integer, ForeignKey("spaces.id", ondelete="CASCADE"), nullable=False)
    __table_args__ = (
        Index("ix_meal_wishes_space_status_date", "space_id", "status", "target_date", "id"),
        CheckConstraint("(recipe_id IS NULL) <> (text IS NULL)", name="ck_meal_wishes_content"),
        CheckConstraint(
            "HEX(target_slot) IN (HEX('breakfast'), HEX('lunch'), HEX('afternoon_tea'), "
            "HEX('dinner'), HEX('late_night')) OR target_slot IS NULL",
            name="ck_meal_wishes_target_slot",
        ),
        CheckConstraint(
            "HEX(status) IN (HEX('open'), HEX('planned'), HEX('dismissed'))",
            name="ck_meal_wishes_status",
        ),
    )

    id = Column(Integer, primary_key=True)
    recipe_id = Column(Integer, ForeignKey("recipes.id", ondelete="RESTRICT"), index=True)
    text = Column(String(100), nullable=True)
    target_date = Column(Date, nullable=True)
    target_slot = Column(String(20), nullable=True)
    proposed_by_member_id = Column(
        Integer, ForeignKey("household_members.id", ondelete="RESTRICT"), nullable=False,
    )
    status = Column(String(10), nullable=False, default="open", server_default="open", index=True)
    meal_id = Column(Integer, ForeignKey("meals.id", ondelete="SET NULL"), nullable=True)
    created_at = Column(DateTime, nullable=False, default=utcnow, server_default=func.now())

    recipe = relationship("Recipe")
    votes = relationship(
        "MealWishVote", order_by="MealWishVote.member_id",
        cascade="all, delete-orphan", passive_deletes=True,
    )

    @property
    def title(self) -> str:
        return self.recipe.title if self.recipe is not None else self.text


class _MemberVote:
    member_id = Column(Integer, ForeignKey("household_members.id", ondelete="RESTRICT"), primary_key=True)
    value = Column(String(8), nullable=False)
    updated_at = Column(DateTime, nullable=False, default=utcnow, server_default=func.now(), onupdate=utcnow)

    @declared_attr
    def member(cls):
        return relationship("HouseholdMember")

    @property
    def member_archived(self) -> bool:
        return self.member.archived


class MealWishVote(_MemberVote, Base):
    __tablename__ = "meal_wish_votes"
    __table_args__ = (CheckConstraint(
        "HEX(value) IN (HEX('want'), HEX('neutral'), HEX('not_want'))", name="ck_meal_wish_votes_value",
    ),)

    wish_id = Column(Integer, ForeignKey("meal_wishes.id", ondelete="CASCADE"), primary_key=True)


class MealEntryVote(_MemberVote, Base):
    __tablename__ = "meal_entry_votes"
    __table_args__ = (CheckConstraint(
        "HEX(value) IN (HEX('want'), HEX('neutral'), HEX('not_want'))", name="ck_meal_entry_votes_value",
    ),)

    entry_id = Column(Integer, ForeignKey("meal_entries.id", ondelete="CASCADE"), primary_key=True)


class RecipeUsageHistory(Base):
    """History of recommendations or cooking events."""
    __tablename__ = "recipe_usage_history"
    __table_args__ = (
        Index("ix_usage_history_space_recipe_event", "space_id", "recipe_id", "event_type", "created_at"),
    )

    space_id = Column(Integer, ForeignKey("spaces.id", ondelete="CASCADE"), nullable=False)

    id = Column(Integer, primary_key=True, autoincrement=True)
    cooked_by_member_id = Column(
        Integer, ForeignKey("household_members.id", name="fk_recipe_usage_history_cooked_by_member_id", ondelete="SET NULL"),
    )
    cooked_by = relationship("HouseholdMember", foreign_keys=[cooked_by_member_id], lazy="selectin")
    recipe_id = Column(Integer, ForeignKey("recipes.id"), nullable=False)
    event_type = Column(String(20), nullable=False)
    created_at = Column(DateTime, nullable=False, default=utcnow, server_default=func.now())
    metadata_json = Column(Text, nullable=True)
    meal_id = Column(
        Integer, ForeignKey("meals.id", name="fk_recipe_usage_history_meal_id", ondelete="SET NULL"),
        nullable=True, index=True,
    )

    recipe = relationship("Recipe")


class ProductNotePhoto(Base):
    """A reusable shopping note photo attached to a product name."""
    __tablename__ = "product_note_photos"

    space_id = Column(Integer, ForeignKey("spaces.id", ondelete="CASCADE"), nullable=False)
    __table_args__ = (
        Index("ix_product_note_photos_space_key_position", "space_id", "product_key", "position", "id"),
        {"mysql_charset": "utf8mb4", "mysql_collate": "utf8mb4_bin"},
    )

    id = Column(Integer, primary_key=True)
    product_key = Column(String(510), nullable=False, index=True)
    display_name = Column(String(255), nullable=False)
    sha256 = Column(String(64), nullable=False, index=True)
    width = Column(Integer, nullable=False)
    height = Column(Integer, nullable=False)
    byte_size = Column(Integer, nullable=False)
    position = Column(Integer, nullable=False)
    created_by_member_id = Column(Integer, ForeignKey("household_members.id", ondelete="SET NULL"))
    created_at = Column(DateTime, nullable=False, default=utcnow, server_default=func.now())


class RecipePhoto(Base):
    """Metadata for a recipe JPEG and its thumbnail."""

    __tablename__ = "recipe_photos"

    space_id = Column(Integer, ForeignKey("spaces.id", ondelete="CASCADE"), nullable=True)
    __table_args__ = (
        CheckConstraint("HEX(origin) <> HEX('user') OR space_id IS NOT NULL", name="ck_recipe_photos_origin_space"),
        Index("ix_recipe_photos_space_recipe_position", "space_id", "recipe_id", "position", "id"),
        CheckConstraint(
            "HEX(origin) IN (HEX('howtocook'), HEX('user'))", name="ck_recipe_photos_origin",
        ),
        CheckConstraint(
            "step_number IS NULL OR usage_history_id IS NULL", name="ck_recipe_photos_group",
        ),
        CheckConstraint(
            "HEX(origin) != HEX('howtocook') OR usage_history_id IS NULL",
            name="ck_recipe_photos_source_group",
        ),
        UniqueConstraint("recipe_id", "source_path", name="uq_recipe_photos_source_path"),
    )

    id = Column(Integer, primary_key=True)
    created_by_member_id = Column(
        Integer, ForeignKey("household_members.id", name="fk_recipe_photos_created_by_member_id", ondelete="SET NULL"),
    )
    created_by = relationship("HouseholdMember", foreign_keys=[created_by_member_id], lazy="selectin")
    recipe_id = Column(Integer, ForeignKey("recipes.id"), nullable=False, index=True)
    origin = Column(String(20), nullable=False)
    step_number = Column(Integer)
    usage_history_id = Column(Integer, ForeignKey("recipe_usage_history.id"), index=True)
    position = Column(Integer, nullable=False)
    sha256 = Column(String(64), nullable=False)
    width = Column(Integer, nullable=False)
    height = Column(Integer, nullable=False)
    bytes = Column(Integer, nullable=False)
    caption = Column(String(255))
    source_path = Column(String(500))
    created_at = Column(DateTime, nullable=False, default=utcnow, server_default=func.now())

    cover_choices = relationship("RecipeCoverChoice", lazy="selectin", passive_deletes="all")
    hidden_entries = relationship("RecipePhotoHidden", lazy="selectin", passive_deletes="all")

    @property
    def is_cover(self) -> bool:
        return bool(self.cover_choices)

    @property
    def hidden(self) -> bool:
        return bool(self.hidden_entries)


class RecipePhotoHidden(Base):
    __tablename__ = "recipe_photo_hidden"

    space_id = Column(Integer, ForeignKey("spaces.id", ondelete="CASCADE"), primary_key=True)
    photo_id = Column(Integer, ForeignKey("recipe_photos.id", ondelete="CASCADE"), primary_key=True, index=True)


class RecipeCoverChoice(Base):
    __tablename__ = "recipe_cover_choices"

    space_id = Column(Integer, ForeignKey("spaces.id", ondelete="CASCADE"), primary_key=True)
    recipe_id = Column(Integer, ForeignKey("recipes.id", ondelete="CASCADE"), primary_key=True, index=True)
    photo_id = Column(Integer, ForeignKey("recipe_photos.id", ondelete="CASCADE"), nullable=False, index=True)



class ActivityLog(Base):
    __tablename__ = "activity_log"

    space_id = Column(Integer, ForeignKey("spaces.id", ondelete="CASCADE"), nullable=True)
    __table_args__ = (
        CheckConstraint("(HEX(entity_type) = HEX('account')) = (space_id IS NULL)", name="ck_activity_log_account_space"),
        Index("ix_activity_log_space_occurred", "space_id", "occurred_at", "id"),
        CheckConstraint("HEX(source) IN (HEX('app'), HEX('system'))", name="ck_activity_log_source"),
        Index("ix_activity_log_entity", "entity_type", "entity_id"),
        {"sqlite_autoincrement": True},
    )

    id = Column(Integer, primary_key=True)
    occurred_at = Column(DateTime, nullable=False, default=utcnow, server_default=func.now(), index=True)
    operation_id = Column(String(36), nullable=False)
    member_id = Column(Integer, ForeignKey("household_members.id", ondelete="SET NULL"), index=True)
    source = Column(String(8), nullable=False)
    action = Column(String(80), nullable=False)
    entity_type = Column(String(50), nullable=False)
    entity_id = Column(String(255), nullable=False)
    changes = Column(JSON, nullable=False)

    member = relationship("HouseholdMember", lazy="joined")


class AIDailyUsage(Base):
    __tablename__ = "ai_daily_usage"

    usage_date = Column(Date, primary_key=True)
    scope = Column(String(64), primary_key=True)
    request_count = Column(Integer, nullable=False)


class AIJob(Base):
    __tablename__ = "ai_jobs"

    space_id = Column(Integer, ForeignKey("spaces.id", ondelete="CASCADE"), nullable=False)
    __table_args__ = (
        Index("ix_ai_jobs_space_created", "space_id", "created_at", "id"),
        CheckConstraint(
            "HEX(kind) IN (HEX('intake_parse'), HEX('recipe_parse'), HEX('recipe_guess'))",
            name="ck_ai_jobs_kind",
        ),
        CheckConstraint(
            "HEX(status) IN (HEX('queued'), HEX('running'), HEX('succeeded'), HEX('failed'), HEX('cancelled'))",
            name="ck_ai_jobs_status",
        ),
    )

    id = Column(String(36), primary_key=True)
    account_id = Column(Integer, ForeignKey("accounts.id", ondelete="SET NULL"))
    kind = Column(String(32), nullable=False)
    status = Column(String(16), nullable=False)
    error_code = Column(String(80))
    member_id = Column(Integer, ForeignKey("household_members.id", ondelete="SET NULL"))
    request = Column(JSON, nullable=False)
    result = Column(JSON(none_as_null=True))
    created_at = Column(DateTime, nullable=False, default=utcnow, server_default=func.now(), index=True)
    started_at = Column(DateTime)
    finished_at = Column(DateTime)
    expires_at = Column(DateTime, index=True)


class DiningNote(Trashable, Base):
    __tablename__ = "dining_notes"

    space_id = Column(Integer, ForeignKey("spaces.id", ondelete="CASCADE"), nullable=False)
    __table_args__ = (
        Index("ix_dining_notes_space_eaten", "space_id", "eaten_on", "id"),
        CheckConstraint("rating BETWEEN 1 AND 5", name="ck_dining_notes_rating"),
    )

    id = Column(Integer, primary_key=True)
    title = Column(String(100), nullable=False)
    place = Column(String(100))
    eaten_on = Column(Date, nullable=False, index=True)
    taste_notes = Column(Text)
    rating = Column(Integer)
    member_id = Column(Integer, ForeignKey("household_members.id", ondelete="SET NULL"))
    recipe_id = Column(Integer, ForeignKey("recipes.id", ondelete="SET NULL"), index=True)
    created_at = Column(DateTime, nullable=False, default=utcnow, server_default=func.now())
    updated_at = Column(DateTime, nullable=False, default=utcnow, server_default=func.now(), onupdate=utcnow)


class DiningNotePhoto(Base):
    __tablename__ = "dining_note_photos"

    id = Column(Integer, primary_key=True)
    note_id = Column(Integer, ForeignKey("dining_notes.id", ondelete="CASCADE"), nullable=False, index=True)
    sha256 = Column(String(64), nullable=False, index=True)
    position = Column(Integer, nullable=False)
    created_at = Column(DateTime, nullable=False, default=utcnow, server_default=func.now())

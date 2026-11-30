"""Category system business logic."""

import uuid
from typing import Optional

from sqlalchemy import select, update
from sqlalchemy.orm import Session

from stock_manager.api import activity
from stock_manager.api.models import Category
from stock_manager.api.space_scope import current_space

# ─── Constants ─────────────────────────────────────────────────────

RECIPE_USAGE_ALWAYS = "always"
RECIPE_USAGE_CONDITIONAL = "conditional"
RECIPE_USAGE_NEVER = "never"
RECIPE_USAGES = {"always", "conditional", "never"}
RECIPE_ALLOWED_USAGES = ("always", "conditional")

DEFAULT_CATEGORIES = [
    # (name, slug, parent_slug, recipe_usage, default_shelf_life_days)
    # Top-level
    ("食品", "food", None, "conditional", None),
    ("药品/健康", "health", None, "never", None),
    ("家居清洁", "household", None, "never", None),
    ("个人护理", "personal_care", None, "never", None),
    ("宠物", "pet", None, "never", None),
    ("母婴", "baby", None, "never", None),
    ("电子/工具", "tools_electronics", None, "never", None),
    ("其他", "other", None, "never", None),
    # Food subcategories
    ("蔬菜", "vegetables", "food", "always", 7),
    ("水果", "fruit", "food", "always", 7),
    ("肉类", "meat", "food", "always", 3),
    ("海鲜", "seafood", "food", "always", 2),
    ("蛋类", "eggs", "food", "always", 30),
    ("乳制品", "dairy", "food", "always", 7),
    ("主食/谷物", "staples_grains", "food", "always", 180),
    ("豆制品", "soy_products", "food", "always", 5),
    ("调味品/香料", "seasonings_spices", "food", "always", 365),
    ("烘焙材料", "baking", "food", "always", 180),
    ("饮品", "drinks", "food", "conditional", 180),
    ("零食", "snacks", "food", "conditional", 90),
    ("冷冻食品", "frozen_food", "food", "conditional", 90),
    ("罐头/包装食品", "canned_packaged", "food", "conditional", 365),
    ("即食/熟食", "ready_to_eat", "food", "conditional", 2),
    ("其他食品", "other_food", "food", "conditional", None),
    # Health subcategories
    ("药品", "medicine", "health", "never", None),
    ("保健品", "supplements", "health", "never", None),
    ("急救用品", "first_aid", "health", "never", None),
    ("医疗器械/耗材", "medical_supplies", "health", "never", None),
    ("消毒防护", "disinfection_protection", "health", "never", None),
    ("其他健康用品", "other_health", "health", "never", None),
    # Household subcategories
    ("清洁剂", "cleaners", "household", "never", None),
    ("洗衣用品", "laundry", "household", "never", None),
    ("纸品", "paper_goods", "household", "never", None),
    ("厨房耗材", "kitchen_supplies", "household", "never", None),
    ("垃圾袋/收纳", "trash_storage", "household", "never", None),
    ("空气/除味", "air_deodorizing", "household", "never", None),
    ("其他家居用品", "other_household", "household", "never", None),
    # Personal care subcategories
    ("洗发护发", "hair_care", "personal_care", "never", None),
    ("沐浴身体护理", "body_care", "personal_care", "never", None),
    ("护肤", "skincare", "personal_care", "never", None),
    ("口腔护理", "oral_care", "personal_care", "never", None),
    ("剃须/美容工具", "grooming_tools", "personal_care", "never", None),
    ("女性护理", "feminine_care", "personal_care", "never", None),
    ("其他个人护理", "other_personal_care", "personal_care", "never", None),
    # Pet subcategories
    ("宠物食品", "pet_food", "pet", "never", 180),
    ("宠物零食", "pet_treats", "pet", "never", 180),
    ("宠物药品/保健", "pet_health", "pet", "never", None),
    ("清洁护理", "pet_cleaning_care", "pet", "never", None),
    ("玩具用品", "pet_toys_supplies", "pet", "never", None),
    ("猫砂/垫料", "litter_bedding", "pet", "never", None),
    ("其他宠物用品", "other_pet", "pet", "never", None),
    # Baby subcategories
    ("婴儿食品/辅食", "baby_food", "baby", "never", 30),
    ("奶粉", "formula", "baby", "never", 365),
    ("尿布/湿巾", "diapers_wipes", "baby", "never", None),
    ("喂养用品", "feeding_supplies", "baby", "never", None),
    ("婴儿护理", "baby_care", "baby", "never", None),
    ("玩具用品", "baby_toys", "baby", "never", None),
    ("其他母婴用品", "other_baby", "baby", "never", None),
    # Tools/electronics subcategories
    ("电池", "batteries", "tools_electronics", "never", None),
    ("灯泡/照明", "lighting", "tools_electronics", "never", None),
    ("小工具", "tools", "tools_electronics", "never", None),
    ("胶带/粘合剂", "tape_adhesives", "tools_electronics", "never", None),
    ("维修耗材", "repair_supplies", "tools_electronics", "never", None),
    ("电子配件", "electronics_accessories", "tools_electronics", "never", None),
    ("其他工具配件", "other_tools_electronics", "tools_electronics", "never", None),
    # Other subcategories
    ("未分类", "uncategorized", "other", "never", None),
]


def _generate_slug(name: str) -> str:
    """Generate a unique slug for user-created categories."""
    short = uuid.uuid4().hex[:8]
    return f"custom-{short}"


# ─── Seed ──────────────────────────────────────────────────────────

def seed_default_categories(db: Session, *, commit: bool = True) -> None:
    """Create default system categories if they do not exist. Idempotent."""
    existing = {c.slug for c in db.query(Category).all()}

    # Build lookup: slug -> Category
    cats: dict[str, Category] = {}

    for name, slug, parent_slug, recipe_usage, default_shelf_life_days in DEFAULT_CATEGORIES:
        if slug in existing:
            continue
        parent_id = None
        if parent_slug:
            # Parent may be created in this run or already exist in the DB (#44).
            parent = cats.get(parent_slug) or get_category_by_slug(db, parent_slug)
            if parent is not None:
                parent_id = parent.id
        cat = Category(
            name=name,
            slug=slug,
            parent_id=parent_id,
            recipe_usage=recipe_usage,
            default_shelf_life_days=default_shelf_life_days,
            is_system=True,
            sort_order=0,
        )
        db.add(cat)
        db.flush()
        cats[slug] = cat

    if cats and commit:
        db.commit()


# ─── Read ───────────────────────────────────────────────────────────

def get_category(db: Session, category_id: int) -> Optional[Category]:
    """Return one category by id."""
    return db.query(Category).filter(Category.id == category_id).first()


def get_category_by_slug(db: Session, slug: str) -> Optional[Category]:
    """Return one category by slug."""
    return db.query(Category).filter(Category.slug == slug).first()


def get_categories_flat(db: Session) -> list[Category]:
    """Return all categories as a flat list."""
    return db.query(Category).order_by(Category.parent_id.is_(None).desc(), Category.sort_order, Category.id).all()


def get_category_tree(db: Session) -> list[dict]:
    """Return categories as a tree."""
    all_cats = get_categories_flat(db)
    cat_map: dict[int, dict] = {}
    roots: list[dict] = []

    for c in all_cats:
        node = {
            "id": c.id,
            "name": c.name,
            "slug": c.slug,
            "parent_id": c.parent_id,
            "recipe_usage": c.recipe_usage,
            "default_shelf_life_days": c.default_shelf_life_days,
            "is_system": c.is_system,
            "sort_order": c.sort_order,
            "created_at": c.created_at,
            "updated_at": c.updated_at,
            "children": [],
        }
        cat_map[c.id] = node

    for c in all_cats:
        node = cat_map[c.id]
        if c.parent_id and c.parent_id in cat_map:
            cat_map[c.parent_id]["children"].append(node)
        else:
            roots.append(node)

    return roots


def get_default_uncategorized(db: Session) -> Category:
    """Return the uncategorized category, creating if needed."""
    cat = get_category_by_slug(db, "uncategorized")
    if cat:
        return cat
    cat = Category(
        name="未分类",
        slug="uncategorized",
        parent_id=None,
        recipe_usage="never",
        is_system=True,
        sort_order=0,
    )
    db.add(cat)
    db.flush()
    return cat


# ─── Validation helpers ─────────────────────────────────────────────

def validate_category_exists(db: Session, category_id: int) -> Category:
    """Raise ValueError if category does not exist."""
    cat = get_category(db, category_id)
    if cat is None:
        if db.info.get("session_account_id") is not None:
            from stock_manager.api.errors import APIError

            raise APIError(404, "category_not_found", "Category not found")
        raise ValueError(f"Category id={category_id} not found")
    return cat


def _is_top_level(cat: Category) -> bool:
    return cat.parent_id is None


def _has_children(db: Session, category_id: int) -> bool:
    return db.query(Category).filter(Category.parent_id == category_id).count() > 0


# ─── CRUD ───────────────────────────────────────────────────────────

@activity.audited()
def create_category(db: Session, data: dict, *, member=None, operation_id=None) -> Category:
    """Create a new category. Validates hierarchy (max 2 levels)."""
    name = data.get("name", "").strip()
    if not name:
        raise ValueError("Category name is required")

    parent_id = data.get("parent_id")
    if parent_id is not None:
        parent = validate_category_exists(db, parent_id)
        if not _is_top_level(parent):
            raise ValueError("Only two levels are allowed. Parent must be a top-level category.")

    # Check duplicate name under same parent
    existing = db.query(Category).filter(
        Category.name == name,
        Category.parent_id == parent_id,
    ).first()
    if existing:
        raise ValueError(f"Category '{name}' already exists under this parent")

    recipe_usage = data.get("recipe_usage")
    if recipe_usage is None:
        if parent_id is not None:
            parent = get_category(db, parent_id)
            recipe_usage = parent.recipe_usage if parent else RECIPE_USAGE_NEVER
        else:
            recipe_usage = RECIPE_USAGE_NEVER

    if recipe_usage not in RECIPE_USAGES:
        raise ValueError(f"Invalid recipe_usage '{recipe_usage}'. Must be one of: always, conditional, never")

    slug = _generate_slug(name)
    sort_order = data.get("sort_order", 0)

    cat = Category(
        name=name,
        slug=slug,
        parent_id=parent_id,
        recipe_usage=recipe_usage,
        default_shelf_life_days=data.get("default_shelf_life_days"),
        is_system=False,
        sort_order=sort_order,
    )
    db.add(cat)
    db.commit()
    db.refresh(cat)
    return cat


def _name_taken_under_parent(
    db: Session, name: str, parent_id: Optional[int], exclude_id: int
) -> bool:
    """True if another category with this name exists under the same parent."""
    parent_cond = Category.parent_id.is_(None) if parent_id is None else Category.parent_id == parent_id
    return db.query(Category).filter(
        Category.name == name, parent_cond, Category.id != exclude_id
    ).first() is not None


@activity.audited()
def update_category(db: Session, category_id: int, data: dict, *, member=None, operation_id=None) -> Optional[Category]:
    """Update a category. System categories cannot change name or parent_id."""
    cat = get_category(db, category_id)
    if cat is None:
        return None

    name = data.get("name")
    recipe_usage = data.get("recipe_usage")
    sort_order = data.get("sort_order")

    # `data` holds only the fields the client sent (exclude_unset), so an
    # explicit "parent_id": null means "move to top level" (#44).
    parent_changed = "parent_id" in data and data["parent_id"] != cat.parent_id
    target_parent_id = data["parent_id"] if parent_changed else cat.parent_id

    if cat.is_system:
        if name is not None or parent_changed:
            raise ValueError("Cannot change name or parent of system categories")

    if parent_changed and target_parent_id is not None:
        if target_parent_id == category_id:
            raise ValueError("Category cannot be its own parent")
        parent = validate_category_exists(db, target_parent_id)
        if not _is_top_level(parent):
            raise ValueError("Only two levels allowed. Parent must be a top-level category.")
        if _has_children(db, category_id):
            raise ValueError("Cannot move a category that has children")

    if name is not None:
        name = name.strip()
        if not name:
            raise ValueError("Category name is required")

    if name is not None or parent_changed:
        final_name = name if name is not None else cat.name
        if _name_taken_under_parent(db, final_name, target_parent_id, category_id):
            raise ValueError(f"Category '{final_name}' already exists under this parent")

    if name is not None:
        cat.name = name
    if parent_changed:
        cat.parent_id = target_parent_id
    if recipe_usage is not None:
        if recipe_usage not in RECIPE_USAGES:
            raise ValueError(f"Invalid recipe_usage '{recipe_usage}'")
        cat.recipe_usage = recipe_usage
    if sort_order is not None:
        cat.sort_order = sort_order
    if "default_shelf_life_days" in data:
        cat.default_shelf_life_days = data["default_shelf_life_days"]

    db.commit()
    db.refresh(cat)
    return cat


@activity.audited()
def delete_category(db: Session, category_id: int, *, member=None, operation_id=None) -> bool:
    """Delete a category if it is not system, has no children, and is not in use."""
    cat = get_category(db, category_id)
    if cat is None:
        return False

    if cat.is_system:
        raise ValueError("Cannot delete system categories")

    if _has_children(db, category_id):
        raise ValueError("Cannot delete a category that has subcategories")

    from stock_manager.api.models import Item, RestockItem

    for model, description in ((Item, "inventory"), (RestockItem, "restock")):
        if db.scalar(select(model.id).where(model.category_id == category_id).limit(1)) is not None:
            raise ValueError(f"Cannot delete a category that is in use by {description} items")

    # These FKs also cover trashed rows. Preserve the rows for restoration
    # without blocking deletion of a category no live stock row uses.
    for model in (Item, RestockItem):
        table = model.__table__
        trashed = (
            table.c.space_id == current_space(db), table.c.category_id == category_id,
            table.c.deleted_at.is_not(None),
        )
        if db.scalar(select(table.c.id).where(*trashed).limit(1)) is not None:
            db.execute(update(table).where(*trashed).values(category_id=get_default_uncategorized(db).id))

    db.delete(cat)
    db.commit()
    return True


# ─── Recipe candidate helpers ───────────────────────────────────────

def query_recipe_candidate_items(
    db: Session,
    include_conditional: bool = True,
):
    """Query for usable stock that recipe features may use (active or
    expiring soon, category not 'never'). Shared by recommendations,
    consume preview and Explore so they always agree.

    Always returns items with recipe_usage='always'.
    Optionally includes 'conditional' items.
    Never includes 'never' items.
    """
    from stock_manager.api.models import Item
    from stock_manager.api.services import ensure_fresh_statuses

    ensure_fresh_statuses(db)
    usages = list(RECIPE_ALLOWED_USAGES) if include_conditional else [RECIPE_USAGE_ALWAYS]
    return (
        db.query(Item)
        .join(Category, Item.category_id == Category.id)
        .filter(
            Item.status.in_(["active", "expiring soon"]),
            Category.recipe_usage.in_(usages),
        )
    )

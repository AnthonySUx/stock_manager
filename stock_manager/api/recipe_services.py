"""Business logic for recipe features."""
import json
from collections import defaultdict
from dataclasses import dataclass
from datetime import timedelta
from decimal import Decimal
from hashlib import sha256
from math import isfinite
from typing import Optional

from sqlalchemy import LargeBinary, cast, case, delete, func, select, update
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session, selectinload

from stock_manager.api import activity, media
from stock_manager.api.cross_space import target_space
from stock_manager.api.auth import AuthContext
from stock_manager.api.photo_services import choose_cover, move_orphaned_step_photos, visible_photo
from stock_manager.api.space_scope import current_space, require_visible_ids, use_space
from stock_manager.api.stock_hold_services import held_by_others, release_dish
from stock_manager.api.category_services import RECIPE_USAGE_NEVER, query_recipe_candidate_items
from stock_manager.api.equipment_services import (
    load_recipe_equipment,
    meets_equipment_requirements,
    replace_recipe_equipment,
)
from stock_manager.api.errors import APIError
from stock_manager.api.ingredient_lexicon import get_lexicon, ingredient_fields, ingredient_match, normalize, resolve
from stock_manager.api.localization import display_locale, household_locale
from stock_manager.api.meal_services import finish_meal_if_cooked, meal_for_cook
from stock_manager.api.models import (
    DiningNote,
    Item,
    Meal,
    MealEntry,
    MealEntryVote,
    MealWish,
    Recipe,
    RecipeFavorite,
    RecipeCoverChoice,
    RecipeEquipment,
    RecipeIngredient,
    RecipePhoto,
    RecipePhotoHidden,
    RecipeStep,
    RecipeTranslation,
    RecipeUsageHistory,
    RestockItem,
    utcnow,
)
from stock_manager.api.recipe_schemas import IngredientResponse, RecipeCreate, RecipeDraft, RecipeUpdate
from stock_manager.api.recipe_translations import (
    active_translation, aligned_translation, display_fields, ingredient_names, ingredients_by_id,
    load_translations, ordered_ingredients, translate_ingredients,
)
from stock_manager.api.quantity import (
    normalize_unit,
    parse_quantity,
    quantize_stock_quantity,
    round_stock_quantity,
    same_unit,
)
from stock_manager.api.services import _add_stock_to_restock, deduct_item_quantity
from stock_manager.api.text_search import contains_ci


# Water and ice are assumed to be available in every household (#137).
ALWAYS_AVAILABLE_INGREDIENTS = frozenset({
    "水", "清水", "开水", "温水", "热水", "凉水", "冷水", "冰水", "沸水",
    "凉白开", "饮用水", "纯净水", "冰", "冰块",
})


_ALWAYS_AVAILABLE_CONCEPTS = frozenset({"water", "warm_water", "ice", "ice_water"})
_ALWAYS_AVAILABLE_NAMES = ALWAYS_AVAILABLE_INGREDIENTS | {
    "".join(label.lower().split())
    for concept in _ALWAYS_AVAILABLE_CONCEPTS
    for words in get_lexicon().concepts[concept].names.values()
    for label in (words.name, *words.aliases)
}


def is_always_available(name: str | None) -> bool:
    """Water and ice never count as missing or as stock to deduct."""
    return name is not None and "".join(name.lower().split()) in _ALWAYS_AVAILABLE_NAMES


DEFAULT_SYNONYM_MAP: dict[str, list[str]] = get_lexicon().synonym_map()
SYNONYM_MAP: dict[str, list[str]] = dict(DEFAULT_SYNONYM_MAP)


def _synonym_index(mapping: dict[str, list[str]]) -> dict[str, str]:
    index: dict[str, str] = {}
    for primary, aliases in mapping.items():
        for name in (primary, *aliases):
            index.setdefault(name.lower(), primary)
    return index


_LEGACY_SYNONYM_INDEX = _synonym_index(get_lexicon().document.legacy_server_aliases)


def load_synonym_map(map_data: dict[str, list[str]]) -> None:
    """Replace the exact synonym map for legacy consumers such as title matching."""
    global SYNONYM_MAP, _LEGACY_SYNONYM_INDEX
    SYNONYM_MAP = map_data
    _LEGACY_SYNONYM_INDEX = _synonym_index(map_data)


def _normalize_name(name: str) -> str:
    """Keep exact raw/canonical spellings for shopping and legacy callers."""
    text = name.strip()
    return _LEGACY_SYNONYM_INDEX.get(text.lower(), text)


def _name_keys(name: str | None) -> set[str]:
    """Return exact raw and synonym-map keys for non-recipe callers."""
    text = (name or "").strip()
    return {text.lower(), _normalize_name(text).lower()} if text else set()


# ─── CRUD ────────────────────────────────────────────────────────


def get_recipes(
    db: Session,
    *,
    source_type: Optional[str] = None,
    category: Optional[str] = None,
    query: Optional[str] = None,
    favorite_only: bool = False,
    cookable_only: bool = False,
    limit: int = 20,
    offset: int = 0,
    display_language: str = "zh-CN",
) -> list[Recipe]:
    """Return recipes matching filters. Sorted by user relevance when query is provided.

    Filtering, sorting and paging all run in SQL, so only one page of
    recipes is loaded (#48). Sorting:
    - no query: favorites, then favorited-or-cooked, then user-created, then id;
    - query: highest search score first, then id. Score = user-created 100,
      favorite 80, cooked 60, title equal 50 / contains 40, an ingredient
      contains it 25, description contains it 10.
    """
    fav_ids = select(RecipeFavorite.recipe_id)
    cooked_ids = select(RecipeUsageHistory.recipe_id).where(
        RecipeUsageHistory.event_type == "cooked"
    )
    is_fav = Recipe.id.in_(fav_ids)
    is_cooked = Recipe.id.in_(cooked_ids)

    q = db.query(Recipe).options(selectinload(Recipe.ingredients))

    if source_type:
        q = q.filter(Recipe.source_type == source_type)
    if category:
        q = q.filter(func.lower(Recipe.category) == category.lower())
    translated_title = None
    title_hit = title_exact = None
    if query:
        title_hit = contains_ci(Recipe.title, query)
        title_exact = func.lower(Recipe.title) == query.lower().strip()
        if display_language in ("ja", "en"):
            translated_title = select(RecipeTranslation.title).where(
                *active_translation(display_language),
            ).correlate(Recipe).scalar_subquery()
            title_hit = title_hit | contains_ci(translated_title, query)
            title_exact = title_exact | (func.lower(translated_title) == query.lower().strip())
        q = q.filter(title_hit | contains_ci(func.coalesce(Recipe.description, ""), query))
    if favorite_only:
        q = q.filter(is_fav)
    if cookable_only:
        q = q.filter(meets_equipment_requirements())

    if not query:
        q = q.order_by(
            case((is_fav, 0), else_=1),
            case((is_fav | is_cooked, 0), else_=1),
            case((Recipe.is_user_created, 0), else_=1),
            Recipe.id,
        )
    else:
        q_lower = query.lower().strip()

        def contains(column):
            # Plain substring test (not LIKE), so % and _ are literal.
            return func.instr(func.lower(column), q_lower) > 0

        title_contains = contains(Recipe.title)
        if translated_title is not None:
            title_contains = title_contains | contains(translated_title)
        ingredient_hit = (
            select(RecipeIngredient.id)
            .where(
                RecipeIngredient.recipe_id == Recipe.id,
                contains(RecipeIngredient.ingredient_name)
                | contains(func.coalesce(RecipeIngredient.normalized_name, "")),
            )
            .exists()
        )
        # instr(x, '') is 1, so an empty description must be excluded explicitly.
        has_description = func.coalesce(Recipe.description, "") != ""
        score = (
            case((Recipe.is_user_created, 100), else_=0)
            + case((is_fav, 80), else_=0)
            + case((is_cooked, 60), else_=0)
            + case((title_exact, 50), (title_contains, 40), else_=0)
            + case((ingredient_hit, 25), else_=0)
            + case((has_description & contains(Recipe.description), 10), else_=0)
        )
        q = q.order_by(score.desc(), Recipe.id)

    return q.offset(offset).limit(limit).all()


def get_recipe_flags(db: Session, recipe_ids: list[int]) -> tuple[set[int], set[int]]:
    """(favorite ids, cooked ids) among `recipe_ids`, in two queries (#48)."""
    if not recipe_ids:
        return set(), set()
    favorites = {
        row[0] for row in db.query(RecipeFavorite.recipe_id)
        .filter(RecipeFavorite.recipe_id.in_(recipe_ids))
    }
    cooked = {
        row[0] for row in db.query(RecipeUsageHistory.recipe_id)
        .filter(
            RecipeUsageHistory.recipe_id.in_(recipe_ids),
            RecipeUsageHistory.event_type == "cooked",
        )
        .distinct()
    }
    return favorites, cooked


def get_recipe(db: Session, recipe_id: int) -> Optional[Recipe]:
    """Return one recipe by id."""
    return db.query(Recipe).filter(Recipe.id == recipe_id).first()


def load_explore_inventory(
    db: Session, selected_ids: list[int],
) -> tuple[list[dict], list[int], Optional[str]]:
    """Load recipe-eligible inventory, rejected selections, and the household locale."""
    query = query_recipe_candidate_items(db)
    wanted = list(dict.fromkeys(selected_ids))
    if wanted:
        query = query.filter(Item.id.in_(wanted))
    query = query.order_by((Item.status == "expiring soon").desc(), Item.id)
    items = query.all() if wanted else query.limit(300).all()

    found = {item.id for item in items}
    bad_ids = [item_id for item_id in wanted if item_id not in found]
    inventory = [
        {"name": item.name, "quantity": float(item.quantity_value), "unit": item.quantity_unit,
         "status": item.status, "recipe_usage": item.category.recipe_usage}
        for item in items
    ]
    return inventory, bad_ids, household_locale(db)


def recipe_draft_hash(data: RecipeDraft | RecipeCreate) -> str:
    """Hash draft content excluding category, equipment, and source URL.

    Older iOS clients omit equipment when saving, so its omission must
    preserve the AI draft identity.
    """
    fields = RecipeDraft.model_fields.keys() - {"category", "equipment", "source_url"}
    content = data.model_dump(mode="json", include=fields)
    canonical = json.dumps(content, sort_keys=True, ensure_ascii=False, separators=(",", ":"))
    return sha256(canonical.encode("utf-8")).hexdigest()


def is_user_editable(recipe: Recipe) -> bool:
    return recipe.source_type in ("user", "ai_saved")


@activity.audited()
def create_recipe(db: Session, data: RecipeCreate, source_type: str = "user", *, member=None, operation_id=None) -> Recipe:
    """Create a new recipe (user-created or AI-saved)."""
    recipe = add_recipe(db, data, source_type)
    db.commit()
    db.refresh(recipe)
    return recipe


def add_recipe(db: Session, data: RecipeCreate, source_type: str = "user") -> Recipe:
    """Add a recipe to the caller's transaction."""
    recipe = Recipe(
        source_type=source_type,
        source_name="User" if source_type == "user" else "AI",
        source_url=data.source_url,
        title=data.title,
        category=data.category,
        description=data.description,
        difficulty=data.difficulty,
        servings=data.servings,
        cook_time_minutes=data.cook_time_minutes,
        raw_markdown=data.raw_markdown,
        is_user_created=source_type in ("user", "ai_saved"),
    )
    db.add(recipe)
    db.flush()

    locale = household_locale(db)
    for ing in data.ingredients:
        normalized = _normalize_name(ing.ingredient_name)
        db.add(RecipeIngredient(
            recipe_id=recipe.id,
            ingredient_name=ing.ingredient_name,
            normalized_name=normalized or ing.ingredient_name,
            **ingredient_fields(ing.ingredient_name, locale=locale),
            quantity=ing.quantity,
            unit=ing.unit,
            is_optional=ing.is_optional,
            is_seasoning=ing.is_seasoning,
            sort_order=ing.sort_order,
        ))

    for step in data.steps:
        db.add(RecipeStep(
            recipe_id=recipe.id,
            step_number=step.step_number,
            instruction=step.instruction,
        ))

    if data.equipment:
        replace_recipe_equipment(db, recipe.id, data.equipment)
    return recipe


@media.file_transaction()
@activity.audited()
def update_recipe(db: Session, recipe_id: int, data: RecipeUpdate, *, member=None, operation_id=None) -> Optional[Recipe]:
    """Update an editable recipe and mark edited AI drafts as user recipes."""
    recipe = db.query(Recipe).filter(Recipe.id == recipe_id).with_for_update().first()
    if recipe is None:
        return None
    if not is_user_editable(recipe):
        return None  # cannot edit HowToCook recipes directly

    update_data = data.model_dump(exclude_unset=True, exclude={"ingredients", "steps", "equipment"})
    for key, value in update_data.items():
        setattr(recipe, key, value)

    if data.ingredients is not None:
        previous = db.query(RecipeIngredient).filter(
            RecipeIngredient.recipe_id == recipe_id,
            RecipeIngredient.recipe_id.in_(select(Recipe.id).where(
                Recipe.space_id == current_space(db), Recipe.deleted_at.is_(None),
            )),
        )
        activity.note_deleted(db, previous.with_for_update().all())
        previous.delete()
        locale = household_locale(db)
        for ing in data.ingredients:
            normalized = _normalize_name(ing.ingredient_name)
            db.add(RecipeIngredient(
                recipe_id=recipe.id,
                ingredient_name=ing.ingredient_name,
                normalized_name=normalized or ing.ingredient_name,
                **ingredient_fields(ing.ingredient_name, locale=locale),
                quantity=ing.quantity,
                unit=ing.unit,
                is_optional=ing.is_optional,
                is_seasoning=ing.is_seasoning,
                sort_order=ing.sort_order,
            ))

    if data.steps is not None:
        move_orphaned_step_photos(db, recipe_id, {step.step_number for step in data.steps})
        previous = db.query(RecipeStep).filter(
            RecipeStep.recipe_id == recipe_id,
            RecipeStep.recipe_id.in_(select(Recipe.id).where(
                Recipe.space_id == current_space(db), Recipe.deleted_at.is_(None),
            )),
        )
        activity.note_deleted(db, previous.with_for_update().all())
        previous.delete()
        for step in data.steps:
            db.add(RecipeStep(
                recipe_id=recipe.id,
                step_number=step.step_number,
                instruction=step.instruction,
            ))

    if data.equipment is not None:
        replace_recipe_equipment(db, recipe_id, data.equipment)

    # Replacing child rows does not trigger the parent's onupdate default.
    if data.ingredients is not None or data.steps is not None or data.equipment is not None:
        recipe.updated_at = utcnow()

    if recipe.source_type == "ai_saved" and (
        update_data or data.ingredients is not None or data.steps is not None or data.equipment is not None
    ):
        recipe.source_type = "user"
        recipe.source_name = "User"
        recipe.is_user_created = True

    db.commit()
    db.refresh(recipe)
    return recipe


def release_recipe_references(db: Session, recipe_ids: list[int]) -> None:
    """Release household references before either recipe deletion path."""
    meals = select(Meal.id)
    scoped = not db.info.get("space_bypass")
    if scoped:
        meals = meals.where(Meal.space_id == current_space(db))
    planned_meals = meals.where(Meal.status == "planned", Meal.deleted_at.is_(None))
    planned_entries = (MealEntry.recipe_id.in_(recipe_ids), MealEntry.meal_id.in_(planned_meals))
    if activity.active(db):
        entry_ids = select(MealEntry.id).where(*planned_entries)
        activity.note_deleted(db, db.scalars(select(MealEntryVote).where(MealEntryVote.entry_id.in_(entry_ids))))
        activity.note_deleted(db, db.scalars(select(MealEntry).where(*planned_entries)))
    db.execute(delete(MealEntry).where(*planned_entries))
    for model in (MealEntry, MealWish):
        conditions = [model.recipe_id.in_(recipe_ids)]
        if scoped:
            conditions.append(
                MealEntry.meal_id.in_(meals) if model is MealEntry else MealWish.space_id == current_space(db),
            )
        title = select(func.substr(Recipe.title, 1, 100)).where(
            Recipe.id == model.recipe_id,
        ).scalar_subquery()
        if activity.active(db):
            for row, recipe_title in db.execute(
                select(model, Recipe.title).join(Recipe, model.recipe_id == Recipe.id)
                .where(*conditions),
            ):
                activity.note_bulk_change(db, [row], {"recipe_id": None, "text": recipe_title[:100]})
        db.execute(update(model).where(*conditions).ordered_values(
            (model.text, title), (model.recipe_id, None),
        ).execution_options(synchronize_session=False))
    dining_refs = DiningNote.recipe_id.in_(recipe_ids)
    if scoped:
        dining_refs = dining_refs & (DiningNote.space_id == current_space(db))
    if activity.active(db):
        activity.note_bulk_change(
            db, db.scalars(select(DiningNote).where(dining_refs).with_for_update()), {"recipe_id": None},
        )
    db.execute(update(DiningNote).where(dining_refs).values(recipe_id=None))


@media.file_transaction()
@activity.audited()
def delete_recipe(db: Session, recipe_id: int, *, member=None, operation_id=None) -> bool:
    """Delete a user-created recipe."""
    recipe = db.query(Recipe).filter(Recipe.id == recipe_id).with_for_update().first()
    if recipe is None:
        return False
    if not is_user_editable(recipe):
        return False
    release_recipe_references(db, [recipe_id])
    space_id = current_space(db)
    favorites = db.query(RecipeFavorite).filter(
        RecipeFavorite.space_id == space_id, RecipeFavorite.recipe_id == recipe_id,
    )
    activity.note_deleted(db, favorites.all())
    favorites.delete(synchronize_session=False)
    # Audit the logical deletion of children even though their rows are
    # retained and hidden by the parent criterion until restore or purge.
    for model in (RecipeIngredient, RecipeStep, RecipeEquipment, RecipePhoto, RecipeUsageHistory):
        activity.note_deleted(db, db.scalars(select(model).where(model.recipe_id == recipe_id)))
    forks = (Recipe.space_id == space_id, Recipe.base_recipe_id == recipe_id)
    activity.note_bulk_change(db, db.scalars(select(Recipe).where(*forks)), {"base_recipe_id": None})
    db.execute(update(Recipe).where(*forks).values(base_recipe_id=None))
    recipe.deleted_at = utcnow()
    recipe.deleted_by_member_id = activity.actor_member_id(member)
    db.commit()
    return True


def _recipe_copy_rows(db: Session, original: Recipe, *, include_hidden: bool, display_language: str):
    # Materialize source data before switching the session to another space.
    builtin = not is_user_editable(original)
    if builtin:
        base_id = original.id
    else:
        # Built-in IDs are global, so a fork's copy can keep its built-in base.
        # A link to another household recipe is dropped instead.
        base_id = original.base_recipe_id and db.scalar(select(Recipe.id).where(
            Recipe.id == original.base_recipe_id, Recipe.space_id.is_(None),
        ))
    translation = load_translations(db, [original.id], display_language).get(original.id) if builtin else None
    translated = ingredients_by_id(translation, original.ingredients)
    if translation and (len(translation.steps) != len(original.steps) or len(translated) != len(original.ingredients)):
        translation, translated = None, {}

    def ingredient_copy(ing):
        localized = translated.get(ing.id)
        fields = ingredient_fields(ing.ingredient_name, recipe_path=original.source_path)
        if localized:
            fields.update(concept_id=ing.concept_id, form_id=ing.form_id, lexicon_version=ing.lexicon_version)
        return RecipeIngredient(
            ingredient_name=localized.name if localized else ing.ingredient_name,
            normalized_name=normalize(localized.name) if localized else ing.normalized_name,
            **fields,
            quantity=localized.quantity if localized else ing.quantity,
            unit=localized.unit if localized else ing.unit,
            is_optional=ing.is_optional, is_seasoning=ing.is_seasoning, sort_order=ing.sort_order,
        )

    recipe = Recipe(
        source_type="user" if builtin else original.source_type,
        source_name="User" if builtin else original.source_name,
        source_url=original.source_url,
        title=translation.title if translation else original.title,
        category=recipe_dish_category(original) if builtin else original.category,
        description=original.description,
        difficulty=original.difficulty,
        servings=original.servings,
        cook_time_minutes=original.cook_time_minutes,
        raw_markdown=original.raw_markdown,
        is_user_created=True,
        base_recipe_id=base_id,
        ingredients=[ingredient_copy(ing) for ing in original.ingredients],
        steps=[RecipeStep(
            step_number=step.step_number,
            instruction=translation.steps[index] if translation else step.instruction,
        ) for index, step in enumerate(original.steps)],
    )
    equipment = load_recipe_equipment(db, [original.id]).get(original.id, [])
    query = select(RecipePhoto).where(
        RecipePhoto.recipe_id == original.id, RecipePhoto.usage_history_id.is_(None),
    ).order_by(RecipePhoto.position, RecipePhoto.id)
    if not include_hidden:
        query = query.where(visible_photo(db))
    photos = {photo.id: RecipePhoto(
        origin=photo.origin, step_number=photo.step_number, position=photo.position,
        caption=photo.caption, sha256=photo.sha256, width=photo.width, height=photo.height,
        bytes=photo.bytes, created_at=photo.created_at,
    ) for photo in db.scalars(query)}
    cover_id = db.scalar(select(RecipeCoverChoice.photo_id).where(
        RecipeCoverChoice.recipe_id == original.id,
    ))
    hidden_ids = set(db.scalars(select(RecipePhotoHidden.photo_id).where(
        RecipePhotoHidden.photo_id.in_(photos),
    ))) if include_hidden else set()
    return recipe, equipment, photos, cover_id, hidden_ids


def _save_recipe_copy(db: Session, recipe, equipment, photos, cover_id, hidden_ids, *, creator_id=None):
    if creator_id is not None:
        recipe.created_by_member_id = creator_id
    db.add(recipe)
    db.flush()
    if equipment:
        replace_recipe_equipment(db, recipe.id, equipment)
    for photo in photos.values():
        photo.recipe_id = recipe.id
        photo.space_id = recipe.space_id
    db.add_all(photos.values())
    db.flush()
    if cover_id in photos:
        choose_cover(db, recipe.id, photos[cover_id], audit=False)
    db.add_all(RecipePhotoHidden(photo_id=photos[photo_id].id) for photo_id in hidden_ids)
    return recipe


@media.file_transaction()
@activity.audited()
def fork_recipe(db: Session, recipe_id: int, *, member=None, operation_id=None, display_language="zh-CN") -> Optional[Recipe]:
    """Fork a built-in recipe into a user-editable copy."""
    original = db.query(Recipe).filter(Recipe.id == recipe_id).with_for_update().first()
    if original is None or is_user_editable(original):
        return original

    recipe = _save_recipe_copy(db, *_recipe_copy_rows(db, original, include_hidden=False, display_language=display_language))
    db.commit()
    db.refresh(recipe)
    return recipe


@media.file_transaction()
def copy_recipe(db: Session, recipe_id: int, auth: AuthContext, target_id: int, operation_id: str, *, display_language="zh-CN"):
    source_id = current_space(db)
    with target_space(db, auth, target_id) as member:
        with use_space(db, source_id):
            original = get_recipe(db, recipe_id) if 0 < recipe_id <= 2**63 - 1 else None
            if original is None:
                raise APIError(404, "recipe_not_found", "Recipe not found")
            rows = _recipe_copy_rows(db, original, include_hidden=True, display_language=display_language)
        recipe = _save_recipe_copy(db, *rows, creator_id=member.id)
        copied_id = recipe.id
        activity.record(
            db, member=member, action="recipe.copy", entity_type="recipe", entity_id=recipe.id,
            changes={}, operation_id=operation_id,
        )
    db.commit()
    return copied_id


# ─── Favorites ────────────────────────────────────────────────────


@activity.audited()
def add_favorite(db: Session, recipe_id: int, *, member=None, operation_id=None) -> RecipeFavorite | None:
    """Return the favorite, creating it and its history entry when needed."""
    if db.scalar(select(Recipe).where(Recipe.id == recipe_id)) is None:
        return None
    favorites = db.query(RecipeFavorite).filter(RecipeFavorite.space_id == current_space(db), RecipeFavorite.recipe_id == recipe_id)
    existing = favorites.first()
    if existing is not None:
        return existing

    favorite = RecipeFavorite(recipe_id=recipe_id)
    db.add(favorite)
    db.add(RecipeUsageHistory(recipe_id=recipe_id, event_type="favorited"))
    try:
        db.commit()
    except IntegrityError:
        db.rollback()
        existing = favorites.first()
        if existing is None:
            raise
        return existing
    return favorite


@activity.audited()
def remove_favorite(db: Session, recipe_id: int, *, member=None, operation_id=None) -> bool:
    """Remove a recipe from favorites."""
    fav = db.query(RecipeFavorite).filter(
        RecipeFavorite.recipe_id == recipe_id
    ).first()
    if fav is None:
        return False
    db.delete(fav)
    db.commit()
    return True


def is_favorite(db: Session, recipe_id: int) -> bool:
    """Check if a recipe is favorited."""
    return db.query(RecipeFavorite).filter(
        RecipeFavorite.recipe_id == recipe_id
    ).first() is not None


def has_been_cooked(db: Session, recipe_id: int) -> bool:
    """Check if a recipe has been cooked before."""
    return db.query(RecipeUsageHistory).filter(
        RecipeUsageHistory.recipe_id == recipe_id,
        RecipeUsageHistory.event_type == "cooked",
    ).first() is not None


# ─── Usage history ──────────────────────────────────────────────


def record_recommendation(db: Session, recipe_id: int):
    """Record that a recipe was recommended."""
    db.add(RecipeUsageHistory(recipe_id=recipe_id, event_type="recommended"))
    db.commit()


def record_recommendations(db: Session, recipe_ids: list[int]):
    """Record that multiple recipes were recommended (batch)."""
    for recipe_id in recipe_ids:
        db.add(RecipeUsageHistory(recipe_id=recipe_id, event_type="recommended"))
    db.commit()


# ─── Rule-based recommendations ─────────────────────────────────

# Recipes cooked within this many days are down-weighted (#46).
RECENT_COOKED_DAYS = 7

# Today Recommendations scenes -> HowToCook `dishes/<dir>` names (#46).
# Verified against Anduin2017/HowToCook `dishes/` on 2026-11-09:
# aquatic, breakfast, condiment, dessert, drink, meat_dish, semi-finished,
# soup, staple, template, vegetable_dish.
RECOMMENDATION_SCENES = ("all", "breakfast", "meal", "dessert_drink")
SCENE_DISH_CATEGORIES = {
    "breakfast": {"breakfast"},
    "meal": {"meat_dish", "vegetable_dish", "aquatic", "soup", "staple", "semi-finished"},
    "dessert_drink": {"dessert", "drink"},
}
# Directories that exist but belong to no scene (shown only under "all").
_UNSCENED_DISH_CATEGORIES = {"condiment"}
# dishes/ directories that do not hold recipes.
_NON_RECIPE_DISH_DIRS = {"template"}
_KNOWN_DISH_CATEGORIES = set().union(*SCENE_DISH_CATEGORIES.values()) | _UNSCENED_DISH_CATEGORIES
# Free-text categories users may type for their own recipes.
_CATEGORY_ALIASES = {
    "早餐": "breakfast", "早饭": "breakfast",
    "荤菜": "meat_dish", "素菜": "vegetable_dish", "水产": "aquatic",
    "汤": "soup", "汤羹": "soup", "主食": "staple", "半成品": "semi-finished",
    "甜品": "dessert", "甜点": "dessert", "饮品": "drink", "饮料": "drink",
    "调料": "condiment", "酱料": "condiment",
}


def recipe_dish_category(recipe: Recipe) -> Optional[str]:
    """Return the HowToCook-style dish category of a recipe, if known.

    HowToCook recipes use the first directory under `dishes/` in
    `source_path` (some recipes are nested one level deeper, e.g.
    `dishes/meat_dish/口水鸡/口水鸡.md`, so the folder right above the file is
    not reliable). Other recipes use `category`, with Chinese aliases.
    """
    parts = (recipe.source_path or "").replace("\\", "/").split("/")
    if len(parts) >= 3 and parts[0] == "dishes":
        return parts[1]
    raw = (recipe.category or "").strip()
    if not raw:
        return None
    return _CATEGORY_ALIASES.get(raw, raw.lower())


def is_recommendable(recipe: Recipe) -> bool:
    """False for HowToCook rows that are not dishes (tips/, .github/, template),
    which older importers stored as recipes."""
    if recipe.source_type != "howtocook":
        return True
    parts = (recipe.source_path or "").replace("\\", "/").split("/")
    return len(parts) >= 3 and parts[0] == "dishes" and parts[1] not in _NON_RECIPE_DISH_DIRS


def recipe_matches_scene(recipe: Recipe, scene: str) -> bool:
    """True if the recipe belongs in the given Today Recommendations scene.

    Nothing is excluded for good: every recipe appears under "all". The
    user's own recipes (user-created / AI-saved) with no or an unknown
    category count as a meal.
    """
    if scene == "all":
        return True
    category = recipe_dish_category(recipe)
    if category in SCENE_DISH_CATEGORIES[scene]:
        return True
    return (
        scene == "meal"
        and recipe.source_type != "howtocook"
        and category not in _KNOWN_DISH_CATEGORIES
    )


_IngredientKey = tuple[str, str]


def _stock_key(name: str, locale: str | None = None) -> _IngredientKey:
    """`locale` is the household language; it only matters for kanji-only names (人参)."""
    match = resolve(name, locale=locale)
    return ("concept", match.concept_id) if match else ("name", _normalize_name(name).lower())


def _recipe_ingredient_key(ingredient: RecipeIngredient, recipe_path: str | None = None) -> _IngredientKey:
    match = ingredient_match(ingredient, recipe_path=recipe_path)
    if match:
        return "concept", match.concept_id
    return "name", _normalize_name(ingredient.ingredient_name).lower()


def _match_recipe_ingredients(
    ingredients: list[RecipeIngredient], stock: set[_IngredientKey], *, recipe_path: str | None = None,
) -> tuple[list[RecipeIngredient], list[RecipeIngredient]]:
    """Separate matched ingredients from required ingredients missing from stock."""
    matched, missing = [], []
    for ingredient in ingredients:
        if is_always_available(ingredient.ingredient_name):
            continue
        if _recipe_ingredient_key(ingredient, recipe_path) in stock:
            matched.append(ingredient)
        elif not (ingredient.is_seasoning or ingredient.is_optional):
            missing.append(ingredient)
    return matched, missing


def _recommendation_candidates(db: Session, stock: set[_IngredientKey], locale: str | None = None):
    ingredient_name = RecipeIngredient.ingredient_name
    sqlite = db.get_bind().dialect.name == "sqlite"
    if sqlite:
        db.connection().connection.driver_connection.create_function(
            "recipe_whitespace_key", 1, lambda name: "".join(name.lower().split()), deterministic=True,
        )
        available_name = func.recipe_whitespace_key(ingredient_name)
    else:
        available_name = func.lower(func.regexp_replace(ingredient_name, r"[[:space:]]+", ""))
    lexicon = get_lexicon()
    required = (
        select(RecipeIngredient.recipe_id, func.count().label("total"))
        .where(
            RecipeIngredient.is_seasoning.is_(False),
            RecipeIngredient.is_optional.is_(False),
            available_name.notin_(sorted(_ALWAYS_AVAILABLE_NAMES)),
        )
        .group_by(RecipeIngredient.recipe_id)
        .subquery()
    )
    short_recipes = (
        select(Recipe.id)
        .outerjoin(required, required.c.recipe_id == Recipe.id)
        .where(required.c.total.is_(None) | (required.c.total <= 1))
    )
    sources = [select(RecipeFavorite.recipe_id)]
    concepts = sorted(key for kind, key in stock if kind == "concept")
    if concepts:
        sources.append(select(RecipeIngredient.recipe_id).where(RecipeIngredient.concept_id.in_(concepts)))
    if stock:
        # Resolve distinct legacy spellings, not complete recipe rows. Keep
        # this transitional lookup independent of DB Unicode/collation rules.
        legacy_name = ingredient_name if sqlite else cast(ingredient_name, LargeBinary)
        legacy_names = db.scalars(
            select(legacy_name)
            .join(Recipe, Recipe.id == RecipeIngredient.recipe_id)
            .where(RecipeIngredient.concept_id.is_(None))
            .distinct()
        )
        spellings = [name if isinstance(name, str) else name.decode("utf-8") for name in legacy_names]
        matching_names = {name for name in spellings if _stock_key(name, locale) in stock}
        contextual_keys = {
            normalize(alias)
            for path, aliases in lexicon.document.recipe_aliases.items()
            for alias in aliases
            if (match := lexicon.resolve(alias, recipe_path=path)) is not None
            and ("concept", match.concept_id) in stock
        }
        matching_names.update(name for name in spellings if normalize(name) in contextual_keys)
        if matching_names:
            sources.append(select(RecipeIngredient.recipe_id).where(
                RecipeIngredient.concept_id.is_(None), ingredient_name.in_(sorted(matching_names)),
            ))
    return short_recipes.union(*sources).cte("recommendation_candidates")


def get_recommendations(
    db: Session,
    limit: int = 10,
    scene: str = "all",
    *,
    include_ingredients: bool = False,
    requested_language: str | None = None,
    localize_display: bool = False,
) -> list[dict]:
    """Generate rule-based recipe recommendations from inventory.

    Refresh stored inventory statuses before scoring with the current
    inventory and cooking history. The SQL candidates are the union of recipes
    with a matching stock ingredient (including optional items or seasoning),
    favorites, and recipes with at most one required ingredient. Favorites can
    overcome missing ingredients with their bonus. Other unmatched recipes
    with two or more required ingredients always score below zero. Revisit
    these candidate rules when changing the scoring rules. Once household
    equipment is configured, SQL also excludes any recipe with an equipment
    group for which no option is owned. Water and ice are always available,
    so they count neither as required ingredients nor as inventory matches.

    Scoring:
    - Matched ingredient: +10 (conditional category: +6)
    - Expiring ingredient: +40 (conditional category: +20)
    - Missing ingredient: -5
    - Favorite recipe: +15
    - Cooked in the last RECENT_COOKED_DAYS days: -10
    - Not cooked in the last RECENT_COOKED_DAYS days: +5
    """
    if scene not in RECOMMENDATION_SCENES:
        raise ValueError(f"Unknown scene '{scene}'")

    # Gather active inventory - only recipe eligible
    from stock_manager.api.category_services import RECIPE_USAGE_ALWAYS, query_recipe_candidate_items
    items = query_recipe_candidate_items(db).all()

    locale = household_locale(db)
    stock: set[_IngredientKey] = set()
    expiring: set[_IngredientKey] = set()
    always: set[_IngredientKey] = set()
    for item in items:
        key = _stock_key(item.name, locale)
        stock.add(key)
        if item.status == "expiring soon":
            expiring.add(key)
        if item.category.recipe_usage == RECIPE_USAGE_ALWAYS:
            always.add(key)

    candidates = _recommendation_candidates(db, stock, locale)
    recipes = [
        recipe for recipe in db.query(Recipe)
        .join(candidates, candidates.c.id == Recipe.id)
        .filter(meets_equipment_requirements())
        .order_by(Recipe.id)
        if is_recommendable(recipe) and recipe_matches_scene(recipe, scene)
    ]

    # Recipes actually cooked recently (written by POST /recipes/{id}/cook)
    cooked_since = utcnow() - timedelta(days=RECENT_COOKED_DAYS)
    recent_cooked_ids = set(
        row[0] for row in db.query(RecipeUsageHistory.recipe_id).filter(
            RecipeUsageHistory.event_type == "cooked",
            RecipeUsageHistory.created_at >= cooked_since,
        ).all()
    )

    # Get favorite IDs
    fav_ids = set(
        row[0] for row in db.query(RecipeFavorite.recipe_id).all()
    )

    # All candidate ingredients in one query instead of one per recipe (#48).
    ingredients_by_recipe: dict[int, list[RecipeIngredient]] = {r.id: [] for r in recipes}
    if recipes:
        for ing in (
            db.query(RecipeIngredient)
            .filter(RecipeIngredient.recipe_id.in_(list(ingredients_by_recipe)))
            .order_by(RecipeIngredient.id)
        ):
            ingredients_by_recipe[ing.recipe_id].append(ing)

    scored: list[dict] = []

    for recipe in recipes:
        ingredients = ingredients_by_recipe[recipe.id]

        matched_rows, missing_rows = _match_recipe_ingredients(
            ingredients, stock, recipe_path=recipe.source_path,
        )
        matched = [ingredient.ingredient_name for ingredient in matched_rows]
        missing = [ingredient.ingredient_name for ingredient in missing_rows]
        expiring_used = []
        score = 0
        for row in matched_rows:
            key = _recipe_ingredient_key(row, recipe.source_path)
            score += 10 if key in always else 6
            if key in expiring:
                expiring_used.append(row.ingredient_name)
                score += 40 if key in always else 20
        score -= len(missing) * 5
        if recipe.id in fav_ids:
            score += 15
        if recipe.id in recent_cooked_ids:
            score -= 10  # cooked recently: give other dishes a turn
        else:
            score += 5  # not cooked recently

        if score < 0:
            continue

        scored.append({
            "recipe_id": recipe.id,
            "title": recipe.title,
            "score": round(score, 1),
            "matched_inventory_items": matched,
            "expiring_inventory_items": expiring_used,
            "missing_ingredients": missing,
            "is_favorite": recipe.id in fav_ids,
            "is_new_suggestion": recipe.id not in recent_cooked_ids,
            "source_type": recipe.source_type,
        })


    # Highest score first; ties keep recipe id order, so results are stable.
    scored.sort(key=lambda x: (-x["score"], x["recipe_id"]))
    results = scored[:limit]
    language = display_locale(requested_language, None, locale) if localize_display else "zh-CN"
    translations = load_translations(
        db, (row["recipe_id"] for row in results if row["source_type"] == "howtocook"), language,
    )
    paths = {recipe.id: recipe.source_path for recipe in recipes} if include_ingredients else {}
    for result in results:
        recipe_id = result["recipe_id"]
        rows = ordered_ingredients(ingredients_by_recipe[recipe_id])
        translation = aligned_translation(translations.get(recipe_id), rows)
        result.update(display_fields(language, result["title"], translation))
        if translation:
            names = ingredient_names(translation)
            result["missing_ingredients"] = [names.get(name, name) for name in result["missing_ingredients"]]
        if include_ingredients:
            originals = [IngredientResponse.from_row(row, paths[recipe_id]) for row in rows]
            result["ingredients"] = translate_ingredients(originals, translation)
    return results


def _restock_recipe_ingredient(db: Session, ingredient: RecipeIngredient) -> RestockItem:
    quantity, parsed_unit = parse_quantity(ingredient.quantity, ingredient.unit)
    stock_quantity = None
    if quantity is not None and isfinite(quantity) and quantity > 0:
        try:
            stock_quantity = quantize_stock_quantity(quantity) or None
        except ValueError:
            pass  # Keep the gap and let the user choose a quantity that fits in stock.
    unit = ingredient.unit or parsed_unit
    entry = RestockItem(
        name=ingredient.ingredient_name.strip(),
        quantity_value=stock_quantity,
        quantity_unit=unit if unit is None or len(unit) <= 50 else None,
        category_id=None,
        source_item_id=None,
        status="pending",
        notes=None,
    )
    db.add(entry)
    return entry


@activity.audited()
def add_recipe_gaps_to_restock(db: Session, recipe_id: int, *, needed_now: bool = False, member=None, operation_id=None, requested_language: str | None = None) -> dict | None:
    """Queue missing required ingredients using the recommendation match rules."""
    from stock_manager.api.category_services import query_recipe_candidate_items

    recipe = get_recipe(db, recipe_id)
    if recipe is None:
        return None

    # This query may commit a status refresh. Finish it before staging any restock rows.
    inventory = query_recipe_candidate_items(db).all()
    locale = household_locale(db)
    stock = {_stock_key(item.name, locale) for item in inventory}
    _, missing = _match_recipe_ingredients(recipe.ingredients, stock, recipe_path=recipe.source_path)

    created, skipped = [], []
    if not missing:
        return {"created": created, "skipped": skipped}
    language = display_locale(requested_language, None, locale)
    translation = load_translations(db, [recipe_id], language).get(recipe_id)
    translated = ingredients_by_id(translation, recipe.ingredients)

    try:
        pending = db.query(RestockItem).filter(RestockItem.status == "pending").with_for_update()
        pending_by_name = defaultdict(list)
        for row in pending:
            key = ("concept", row.concept_id) if row.concept_id else _stock_key(row.name, locale)
            pending_by_name[key].append(row)
        marked_at = utcnow() if needed_now else None
        for ingredient in missing:
            original_name = ingredient.ingredient_name.strip()
            if not original_name:
                continue
            name = _recipe_ingredient_key(ingredient, recipe.source_path)
            localized = translated.get(ingredient.id)
            localized_name = localized.name.strip() if localized else ""
            display_name = localized_name if 1 <= len(localized_name) <= 255 else original_name
            existing = pending_by_name.get(name)
            if not existing and localized_name and display_name == localized_name:
                existing = pending_by_name.get(_stock_key(localized_name, language))
            if existing:
                skipped_entry = {"name": display_name, "reason": "already_pending"}
                if needed_now:
                    for row in existing:
                        if row.needed_now_at is None:
                            row.needed_now_at = marked_at
                    skipped_entry["marked_needed_now"] = True
                skipped.append(skipped_entry)
                continue
            match = ingredient_match(ingredient, recipe_path=recipe.source_path)
            entry = _restock_recipe_ingredient(db, ingredient)
            entry.name = display_name
            entry.concept_id = match.concept_id if match else None
            entry.needed_now_at = marked_at
            created.append(entry)
            pending_by_name[name].append(entry)
        db.commit()
    except Exception:
        db.rollback()
        raise

    return {"created": created, "skipped": skipped}


# ─── Consume Preview and Cook ─────────────────────────────────────


def _recipe_quantity_text(quantity: Optional[str], unit: Optional[str]) -> Optional[str]:
    """The recipe amount as written, e.g. "500克" or "2 个"; None if absent."""
    q = (quantity or "").strip()
    u = (unit or "").strip()
    if not q:
        return None
    if u and not q.endswith(u):
        return f"{q} {u}"
    return q


def get_consume_preview(db: Session, recipe_id: int, *, requested_language: str | None = None) -> Optional[dict]:
    """Preview which inventory items would be consumed for a recipe.
    Refreshes stored statuses without consuming inventory.
    """
    recipe = db.query(Recipe).filter(Recipe.id == recipe_id).first()
    if recipe is None:
        return None

    ingredients = db.query(RecipeIngredient).filter(
        RecipeIngredient.recipe_id == recipe_id,
    ).order_by(RecipeIngredient.id).all()

    batches = _load_preview_batches(db)
    remaining = {item.id: item.quantity_value for item in batches}
    locale = household_locale(db)
    language = display_locale(requested_language, None, locale)
    translation = load_translations(db, [recipe.id], language).get(recipe.id)
    preview, _ = _preview_recipe(recipe, ingredients, batches, remaining, locale, language, translation)
    return preview


def _load_preview_batches(db: Session) -> list[Item]:
    from stock_manager.api.category_services import query_recipe_candidate_items

    return sorted(query_recipe_candidate_items(db).all(), key=lambda item: (
        item.status != "expiring soon", item.current_expiration_date, item.id,
    ))


@dataclass
class _PreviewNeed:
    name: str
    unit: str | None
    key: tuple[_IngredientKey, str]
    needed: Decimal | None
    recipe_id: int
    allocated: Decimal = Decimal(0)
    display_name: str | None = None


def _preview_recipe(
    recipe: Recipe,
    ingredients: list[RecipeIngredient],
    batches: list[Item],
    remaining: dict[int, Decimal],
    locale: str | None = None,
    display_language: str = "zh-CN",
    translation: RecipeTranslation | None = None,
) -> tuple[dict, list[_PreviewNeed]]:
    names_by_item = {item.id: _stock_key(item.name, locale) for item in batches}
    used_in_recipe: set[int] = set()
    suggestions, unmatched = [], []
    needs: list[_PreviewNeed] = []

    translated = ingredients_by_id(translation, ingredients)
    if len(translated) != len(ingredients):
        translation = None
    for ingredient in ingredients:
        localized = translated.get(ingredient.id)
        if ingredient.is_seasoning or ingredient.is_optional or is_always_available(ingredient.ingredient_name):
            continue
        number, recipe_unit = parse_quantity(ingredient.quantity, ingredient.unit)
        needed = (
            round_stock_quantity(Decimal(str(number)))
            if number is not None and isfinite(number) else None
        )
        # Keep an explicitly supplied unit for shortages even when the amount is unknown.
        shortage_unit = ingredient.unit if number is None else recipe_unit
        name = ingredient.ingredient_name
        need = _PreviewNeed(
            name, shortage_unit,
            (_recipe_ingredient_key(ingredient, recipe.source_path), normalize_unit(shortage_unit)),
            needed, recipe.id, display_name=localized.name if localized else None,
        )
        needs.append(need)
        matches = [
            item for item in batches
            if item.id not in used_in_recipe and remaining[item.id] > 0
            and need.key[0] == names_by_item[item.id]
        ]
        if not matches:
            unmatched.append(localized.name if localized else name)
            continue

        compatible = [item for item in matches if same_unit(recipe_unit, item.quantity_unit)]
        allocations = []
        needs_user_input = True
        unfilled = needed if needed is not None else Decimal(0)
        first = compatible[0] if unfilled and compatible else matches[0]
        available_quantity = remaining[first.id]
        if unfilled and compatible:
            for item in compatible:
                quantity = min(unfilled, remaining[item.id])
                allocations.append({"item_id": item.id, "quantity": float(quantity)})
                used_in_recipe.add(item.id)
                remaining[item.id] -= quantity
                need.allocated += quantity
                unfilled -= quantity
                if not unfilled:
                    break
            needs_user_input = unfilled > 0
        else:
            # An unknown amount still reserves the batch within this recipe.
            used_in_recipe.add(first.id)

        suggestions.append({
            "ingredient_name": localized.name if localized else name,
            **({"source_name": name} if localized else {}),
            "item_id": first.id,
            "item_name": first.name,
            "available_quantity": available_quantity,
            "available_unit": first.quantity_unit,
            "recipe_quantity": _recipe_quantity_text(
                localized.quantity if localized else ingredient.quantity, localized.unit if localized else ingredient.unit,
            ),
            "suggested_quantity": allocations[0]["quantity"] if allocations else None,
            "unit": first.quantity_unit,
            "allocations": allocations,
            "needs_user_input": needs_user_input,
            "status": first.status,
            "current_expiration_date": first.current_expiration_date,
            "confidence": "high" if allocations else "low",
        })

    return {
        "recipe_id": recipe.id,
        "title": recipe.title,
        **display_fields(display_language, recipe.title, translation),
        "suggestions": suggestions,
        "unmatched_ingredients": unmatched,
    }, needs


def get_cook_preview(
    db: Session, recipe_ids: list[int], *, requested_language: str | None = None, cook_id: str | None = None,
) -> dict:
    recipes = {
        recipe.id: recipe for recipe in
        db.scalars(select(Recipe).where(Recipe.id.in_(recipe_ids)))
    }
    for recipe_id in recipe_ids:
        if recipe_id not in recipes:
            raise APIError(404, "recipe_not_found", "Recipe not found", recipe_id=recipe_id)

    ingredients_by_recipe: dict[int, list[RecipeIngredient]] = defaultdict(list)
    ingredients = db.scalars(
        select(RecipeIngredient).where(RecipeIngredient.recipe_id.in_(recipe_ids))
        .order_by(RecipeIngredient.id)
    )
    for ingredient in ingredients:
        ingredients_by_recipe[ingredient.recipe_id].append(ingredient)

    batches = _load_preview_batches(db)
    in_use = held_by_others(db, batches, cook_id)
    free = {item.id: item.quantity_value - in_use.get(item.id, 0) for item in batches}
    remaining = dict(free)
    locale = household_locale(db)
    language = display_locale(requested_language, None, locale)
    translations = load_translations(db, recipe_ids, language)
    previews = []
    needs_by_key: dict[tuple[_IngredientKey, str], list[_PreviewNeed]] = defaultdict(list)
    for recipe_id in recipe_ids:
        preview, needs = _preview_recipe(
            recipes[recipe_id], ingredients_by_recipe[recipe_id], batches, remaining, locale, language, translations.get(recipe_id),
        )
        previews.append(preview)
        for need in needs:
            needs_by_key[need.key].append(need)

    return {"recipes": previews, "shortages": _cook_shortages(needs_by_key, batches, free, locale)}


def _cook_shortages(
    needs_by_key: dict[tuple[_IngredientKey, str], list[_PreviewNeed]],
    batches: list[Item],
    free: dict[int, Decimal],
    locale: str | None = None,
) -> list[dict]:
    names_by_item = {item.id: _stock_key(item.name, locale) for item in batches}
    shortages = []
    for (key, unit), needs in needs_by_key.items():
        matching = [item for item in batches if key == names_by_item[item.id]]
        compatible = [item for item in matching if same_unit(unit, item.quantity_unit)]
        if matching and not compatible:
            continue

        total_needed = None
        total_missing = None
        if all(need.needed is not None for need in needs):
            total_needed = sum(need.needed for need in needs)
            total_missing = total_needed - sum(need.allocated for need in needs)
            if total_missing <= 0:
                continue
        elif matching:
            continue

        in_use = sum(item.quantity_value - free[item.id] for item in compatible)
        localized_need = next((need for need in needs if need.display_name is not None), None)
        shortages.append({
            "name": localized_need.display_name if localized_need else needs[0].name,
            **({"source_name": localized_need.name} if localized_need else {}),
            "unit": needs[0].unit,
            "total_needed": float(total_needed) if total_needed is not None else None,
            "total_available": float(sum(free[item.id] for item in compatible)),
            "total_in_use": float(in_use) if in_use else None,
            "total_missing": float(total_missing) if total_missing is not None else None,
            "recipe_ids": list(dict.fromkeys(need.recipe_id for need in needs)),
        })
    return shortages


def _cook_line(db: Session, entry: dict, *, add_depleted_to_restock: bool) -> tuple[dict, dict | None]:
    item_id = entry["item_id"]
    quantity = quantize_stock_quantity(entry["quantity"])
    item, deducted = deduct_item_quantity(db, item_id, quantity, recipe_only=True)
    line = {"item_id": item_id, "ingredient_name": entry.get("ingredient_name", "")}
    if deducted:
        if add_depleted_to_restock and item.quantity_value == 0:
            _add_stock_to_restock(db, item, quantity, source_item_id=item.id)
        return (
            {**line, "result": "consumed", "consumed_quantity": float(quantity)},
            {
                "item_id": item_id,
                "item_name": item.name,
                "consumed_quantity": float(quantity),
                "remaining_quantity": float(item.quantity_value),
                "status": item.status,
            },
        )
    if item is None:
        return {**line, "result": "skipped", "reason": "item_not_found"}, None
    if item.category.recipe_usage == RECIPE_USAGE_NEVER:
        return {**line, "result": "skipped", "reason": "not_recipe_usable"}, None

    return {
        **line, "result": "insufficient", "requested": float(quantity),
        "available": float(item.quantity_value),
    }, None


@activity.audited()
def cook_recipe_and_consume(
    db: Session,
    recipe_id: int,
    consume_items: list[dict],
    notes: Optional[str] = None,
    *,
    add_depleted_to_restock: bool = False,
    meal_id: int | None = None,
    cook_id: str | None = None,
    dish_index: int | None = None,
    member=None, operation_id=None,
) -> Optional[dict]:
    """Record a cook and its successful deductions in a single transaction."""
    entries = {}
    for entry in consume_items:
        item_id = entry["item_id"]
        if item_id in entries:
            raise APIError(422, "duplicate_item", "Duplicate stock item", item_id=item_id)
        entries[item_id] = entry

    recipe = db.query(Recipe).filter(Recipe.id == recipe_id).first()
    if recipe is None:
        return None

    try:
        require_visible_ids(db, Item, entries, code="item_not_found", detail="Item not found")
        meal_context = meal_for_cook(db, meal_id, recipe_id) if meal_id is not None else None
        # Acquire stock locks in the same order across requests.
        outcomes = {
            item_id: _cook_line(db, entries[item_id], add_depleted_to_restock=add_depleted_to_restock)
            for item_id in sorted(entries)
        }
        lines = []
        consumed = []
        for item_id in entries:
            line, deduction = outcomes[item_id]
            lines.append(line)
            if deduction is not None:
                consumed.append(deduction)
        if lines and not consumed:
            raise APIError(
                409, "cook_nothing_consumed", "No stock was consumed", lines=lines,
            )

        history = RecipeUsageHistory(
            recipe_id=recipe_id,
            event_type="cooked",
            meal_id=meal_id,
            metadata_json=json.dumps({"consumed_items": consumed, "notes": notes}, ensure_ascii=False),
        )
        db.add(history)
        db.flush()
        if cook_id is not None:
            release_dish(db, cook_id, recipe_id, dish_index)
        if meal_context is not None:
            finish_meal_if_cooked(db, *meal_context)
        activity.note(
            db, "recipe", recipe_id, before={}, after={}, action="recipe.cook",
            extra={"usage_history_id": history.id, "consumed_lines": lines, "notes": notes, "meal_id": meal_id},
        )
        result = {
            "recipe_id": recipe_id,
            "usage_history_id": history.id,
            "title": recipe.title,
            "consumed_items": consumed,
            "notes": notes,
            "lines": lines,
        }
        db.commit()
    except Exception:
        db.rollback()
        raise

    return result

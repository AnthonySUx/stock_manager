"""Unoptimized get_recommendations from the P7 base revision."""

from datetime import timedelta

from sqlalchemy.orm import Session

from stock_manager.api.models import Recipe, RecipeFavorite, RecipeIngredient, RecipeUsageHistory, utcnow
from stock_manager.api.recipe_services import (
    RECENT_COOKED_DAYS,
    RECOMMENDATION_SCENES,
    _recipe_ingredient_key,
    _stock_key,
    is_always_available,
    is_recommendable,
    recipe_matches_scene,
)


def get_recommendations(
    db: Session,
    limit: int = 10,
    scene: str = "all",
) -> list[dict]:
    """Generate rule-based recipe recommendations from inventory.

    Refresh stored inventory statuses before scoring with the current
    inventory and cooking history.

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

    inventory = {_stock_key(item.name) for item in items}
    expiring = {_stock_key(item.name) for item in items if item.status == "expiring soon"}
    always = {_stock_key(item.name) for item in items if item.category.recipe_usage == RECIPE_USAGE_ALWAYS}

    # Get all recipes in this scene
    recipes = [r for r in db.query(Recipe).order_by(Recipe.id).all() if is_recommendable(r) and recipe_matches_scene(r, scene)]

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

        matched, missing, expiring_used = [], [], []
        score = 0
        for row in ingredients:
            name = row.ingredient_name
            if is_always_available(name):
                continue
            key = _recipe_ingredient_key(row, recipe.source_path)
            if key in inventory:
                matched.append(name)
                score += 10 if key in always else 6
                if key in expiring:
                    expiring_used.append(name)
                    score += 40 if key in always else 20
            elif not (row.is_seasoning or row.is_optional):
                missing.append(name)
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
    return scored[:limit]

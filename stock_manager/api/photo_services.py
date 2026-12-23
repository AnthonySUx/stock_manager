"""Queries and transaction helpers shared by recipes and their photos."""

from collections.abc import Iterable

from sqlalchemy import delete, func, select
from sqlalchemy.orm import Session, raiseload

from stock_manager.api import activity
from stock_manager.api import media
from stock_manager.api.errors import APIError
from stock_manager.api.models import Recipe, RecipeCoverChoice, RecipePhoto, RecipePhotoHidden, RecipeStep
from stock_manager.api.photo_schemas import RecipeCover, RecipePhotoResponse
from stock_manager.api.space_scope import current_space
from stock_manager.api.schemas import SQL_INTEGER_MAX


GROUP_LIMITS = {"gallery": 12, "step": 3, "cooked": 6}


def get_photo_recipe(db: Session, recipe_id: int, *, lock: bool = False) -> Recipe:
    query = select(Recipe).where(Recipe.id == recipe_id)
    recipe = db.scalar(query.with_for_update() if lock else query)
    if recipe is None:
        raise APIError(404, "recipe_not_found", "Recipe not found")
    return recipe


def photo_group(step_number: int | None, usage_history_id: int | None) -> str:
    if usage_history_id is not None:
        return "cooked"
    if step_number is not None:
        return "step"
    return "gallery"


def photo_response(photo: RecipePhoto, *, is_cover: bool | None = None, hidden: bool | None = None) -> RecipePhotoResponse:
    image_url = f"/api/photos/{photo.id}/image"
    return RecipePhotoResponse(
        id=photo.id,
        created_by_member_id=photo.created_by_member_id, created_by=photo.created_by,
        recipe_id=photo.recipe_id,
        origin=photo.origin,
        group=photo_group(photo.step_number, photo.usage_history_id),
        step_number=photo.step_number,
        usage_history_id=photo.usage_history_id,
        position=photo.position,
        is_cover=photo.is_cover if is_cover is None else is_cover,
        hidden=photo.hidden if hidden is None else hidden,
        width=photo.width,
        height=photo.height,
        caption=photo.caption,
        created_at=photo.created_at,
        image_url=image_url,
        thumb_url=f"{image_url}?size=thumb",
    )


def _source_order(photo: RecipePhoto) -> tuple[int, bool, int]:
    # Positions are local to each group. The first imported gallery image wins ties.
    return photo.position, photo.step_number is not None, photo.id


def select_cover(photos: Iterable[RecipePhoto], *, visible_choices: set[int] | None = None) -> RecipeCover:
    chosen = None
    newest = None
    source = None
    for photo in photos:
        if visible_choices is None and photo.hidden:
            continue
        if (photo.is_cover if visible_choices is None else photo.id in visible_choices):
            chosen = photo
            break
        if photo.origin == "user":
            if newest is None or (photo.created_at, photo.id) > (newest.created_at, newest.id):
                newest = photo
        elif source is None or _source_order(photo) < _source_order(source):
            source = photo
    selected = chosen or newest or source
    if selected is None:
        return RecipeCover()
    return RecipeCover(
        cover_mode="chosen" if chosen else "auto",
        cover=photo_response(selected, is_cover=chosen is not None, hidden=False),
    )


def load_covers(db: Session, recipe_ids: list[int]) -> dict[int, RecipeCover]:
    if not media.available() or not recipe_ids:
        return {}
    grouped: dict[int, list[RecipePhoto]] = {}
    space_id = current_space(db)
    chosen = RecipePhoto.cover_choices.any(RecipeCoverChoice.space_id == space_id)
    photos = db.execute(select(RecipePhoto, chosen).where(
        RecipePhoto.recipe_id.in_(recipe_ids), visible_photo(db),
    ).options(raiseload(RecipePhoto.cover_choices), raiseload(RecipePhoto.hidden_entries)))
    choices = set()
    for photo, selected in photos:
        grouped.setdefault(photo.recipe_id, []).append(photo)
        if selected:
            choices.add(photo.id)
    return {recipe_id: select_cover(photos, visible_choices=choices) for recipe_id, photos in grouped.items()}


def visible_photo(db: Session):
    return ~RecipePhoto.hidden_entries.any(RecipePhotoHidden.space_id == current_space(db))


def _note_photo(db: Session, photo: RecipePhoto, action: str) -> None:
    snapshot = activity.snapshot(photo)
    activity.note(db, "recipe_photo", photo.id, before=snapshot, after=snapshot, action=action)


def choose_cover(db: Session, recipe_id: int, photo: RecipePhoto | None, *, audit: bool = True) -> None:
    space_id = current_space(db)
    choice = db.scalar(select(RecipeCoverChoice).where(
        RecipeCoverChoice.space_id == space_id, RecipeCoverChoice.recipe_id == recipe_id,
    ))
    old_photo = None if choice is None else db.scalar(select(RecipePhoto).where(RecipePhoto.id == choice.photo_id))
    if audit and old_photo is not None:
        _note_photo(db, old_photo, "recipe_photo.cover")
    if photo is None:
        if choice is not None:
            db.delete(choice)
        return
    if choice is None:
        db.add(RecipeCoverChoice(space_id=space_id, recipe_id=recipe_id, photo_id=photo.id))
    else:
        choice.photo_id = photo.id
    if audit:
        _note_photo(db, photo, "recipe_photo.cover")


def set_hidden(db: Session, photo: RecipePhoto, hidden: bool) -> None:
    space_id = current_space(db)
    entry = db.scalar(select(RecipePhotoHidden).where(
        RecipePhotoHidden.space_id == space_id, RecipePhotoHidden.photo_id == photo.id,
    ))
    if hidden and entry is None:
        db.add(RecipePhotoHidden(space_id=space_id, photo_id=photo.id))
        if photo.is_cover:
            choose_cover(db, photo.recipe_id, None)
        _note_photo(db, photo, "recipe_photo.update")
    elif not hidden and entry is not None:
        db.delete(entry)
        _note_photo(db, photo, "recipe_photo.update")


def validate_step(db: Session, recipe_id: int, step_number: int) -> None:
    step_numbers = list(db.scalars(
        select(RecipeStep.step_number).where(RecipeStep.recipe_id == recipe_id)
        .distinct().order_by(RecipeStep.step_number)
    ))
    if step_number not in step_numbers:
        raise APIError(422, "photo_step_invalid", "Unknown recipe step", step_numbers=step_numbers)


def photo_group_filter(recipe_id: int, step_number: int | None, history_id: int | None):
    return (
        RecipePhoto.recipe_id == recipe_id,
        RecipePhoto.step_number == step_number,
        RecipePhoto.usage_history_id == history_id,
    )


def ensure_group_capacity(db: Session, recipe_id: int, step_number: int | None,
                          history_id: int | None) -> None:
    group = photo_group(step_number, history_id)
    limit = GROUP_LIMITS[group]
    count = db.scalar(select(func.count(RecipePhoto.id)).where(
        *photo_group_filter(recipe_id, step_number, history_id), RecipePhoto.origin == "user",
    ))
    if count >= limit:
        raise APIError(422, "photo_limit_reached", "Too many photos", group=group, limit=limit)


def next_position(db: Session, recipe_id: int, step_number: int | None = None,
                  history_id: int | None = None) -> int:
    last = db.scalar(select(func.max(RecipePhoto.position)).where(
        *photo_group_filter(recipe_id, step_number, history_id)
    ))
    return 0 if last is None else min(last + 1, SQL_INTEGER_MAX)


def move_orphaned_step_photos(db: Session, recipe_id: int, step_numbers: set[int]) -> None:
    photos = list(db.scalars(select(RecipePhoto).where(
        RecipePhoto.recipe_id == recipe_id,
        RecipePhoto.step_number.is_not(None),
        RecipePhoto.step_number.not_in(step_numbers),
    ).order_by(RecipePhoto.step_number, RecipePhoto.position, RecipePhoto.id)))
    if photos:
        end = next_position(db, recipe_id)
        for index, photo in enumerate(photos, start=end):
            photo.step_number = None
            photo.position = min(index, SQL_INTEGER_MAX)


def delete_recipe_photos(db: Session, recipe_ids: list[int]) -> set[str]:
    match = RecipePhoto.recipe_id.in_(recipe_ids)
    if not db.info.get("space_bypass"):
        match = match & (RecipePhoto.space_id == current_space(db))
    if activity.active(db):
        activity.note_deleted(db, db.scalars(select(RecipePhoto).where(match)))
    hashes = set(db.scalars(select(RecipePhoto.sha256).where(match)))
    db.execute(delete(RecipePhoto).where(match))
    return hashes

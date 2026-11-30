"""Version 1 of the portable household recipe archive."""

import json
import re
import stat
import zlib
from collections import Counter, defaultdict
from contextlib import ExitStack
from dataclasses import asdict
from datetime import datetime, timezone
from hashlib import sha256
from typing import Annotated, BinaryIO, Literal
from zipfile import ZIP_DEFLATED, BadZipFile, ZipFile

from pydantic import BaseModel, Field, ValidationError
from sqlalchemy import select
from sqlalchemy.orm import Session, selectinload

from stock_manager.api import activity, media
from stock_manager.api.equipment_services import load_recipe_equipment
from stock_manager.api.errors import APIError
from stock_manager.api.intake_schemas import MAX_IMAGE_BYTES
from stock_manager.api.models import Recipe, RecipePhoto
from stock_manager.api.photo_services import choose_cover
from stock_manager.api.photo_services import GROUP_LIMITS, photo_group
from stock_manager.api.recipe_schemas import IngredientSchema, RecipeCreate, StepSchema
from stock_manager.api.recipe_services import add_recipe

MAX_ARCHIVE_BYTES = 100 * 1024 * 1024
MAX_JSON_BYTES = 2 * 1024 * 1024
MAX_RECIPES = 200
FORMAT = "stock_manager.recipes"
USER_SOURCES = ("user", "ai_saved")
_PHOTO_PATH = re.compile(r"photos/[0-9a-f]{64}\.jpg")
_ZIP_ERRORS = (BadZipFile, NotImplementedError, RuntimeError, OSError, EOFError, zlib.error)


class ArchivePhoto(BaseModel):
    file: Annotated[str, Field(pattern="^photos/[a-f0-9]{64}\\.jpg$")]
    group: Literal["gallery", "step"]
    step_number: int | None = None
    position: int = Field(ge=0)
    caption: str | None = Field(None, max_length=255)
    is_cover: bool = False


class ArchiveIngredient(IngredientSchema):
    ingredient_name: str = Field(min_length=1, max_length=255)
    quantity: str | None = Field(None, max_length=100)
    unit: str | None = Field(None, max_length=50)


class ArchiveRecipe(RecipeCreate):
    ingredients: list[ArchiveIngredient] = []
    photos: list[ArchivePhoto] = []


class CreatedRecipe(BaseModel):
    index: int
    recipe_id: int | None
    photo_count: int


class SkippedRecipe(BaseModel):
    index: int
    existing_recipe_id: int


class ImportResult(BaseModel):
    created: list[CreatedRecipe]
    skipped: list[SkippedRecipe]


def too_large(limit: int) -> APIError:
    return APIError(413, "import_too_large", "Recipe import exceeds the size limit", max_bytes=limit)


def _issue(index: int | None, field: str, code: str) -> dict:
    return {"index": index, "field": field, "code": code}


def _invalid(errors: list[dict]) -> APIError:
    return APIError(422, "import_invalid", "Invalid recipe import", errors=errors)


def _bad_archive() -> APIError:
    return _invalid([_issue(None, "file", "archive_invalid")])


def _file_name(digest: str) -> str:
    return f"photos/{digest}.jpg"


def _recipe_fields(recipe: Recipe, equipment: list[list[str]]) -> dict:
    return {
        **{field: getattr(recipe, field) for field in (
            "title", "category", "description", "difficulty", "servings", "cook_time_minutes", "source_url",
        )},
        "ingredients": [
            IngredientSchema.model_validate(item, from_attributes=True).model_dump(exclude={"normalized_name"})
            for item in sorted(recipe.ingredients, key=lambda item: (item.sort_order, item.id))
        ],
        "steps": [StepSchema.model_validate(step, from_attributes=True).model_dump() for step in recipe.steps],
        "equipment": equipment,
    }


@media.file_transaction()
def export_recipes(db: Session, output: BinaryIO, ids: list[int] | None, include_photos: bool) -> None:
    statement = select(Recipe).options(selectinload(Recipe.ingredients), selectinload(Recipe.steps)).order_by(Recipe.id)
    if ids is None:
        recipes = list(db.scalars(statement.where(Recipe.source_type.in_(USER_SOURCES))))
    else:
        found = {recipe.id: recipe for recipe in db.scalars(statement.where(Recipe.id.in_(ids)))}
        recipes = []
        for recipe_id in ids:
            recipe = found.get(recipe_id)
            if recipe is None:
                raise APIError(404, "recipe_not_found", "Recipe not found", id=recipe_id)
            if recipe.source_type not in USER_SOURCES:
                raise APIError(422, "recipe_export_not_allowed", "This recipe cannot be exported", id=recipe_id)
            recipes.append(recipe)

    equipment = load_recipe_equipment(db, [recipe.id for recipe in recipes])
    photo_groups = defaultdict(list)
    if include_photos and media.available() and recipes:
        rows = db.scalars(select(RecipePhoto).where(
            RecipePhoto.recipe_id.in_([recipe.id for recipe in recipes]),
            RecipePhoto.origin == "user", RecipePhoto.usage_history_id.is_(None),
        ).order_by(RecipePhoto.created_at, RecipePhoto.id))
        for row in rows:
            photo_groups[row.recipe_id].append(row)

    files = set()
    entries = []
    for recipe in recipes:
        entry = _recipe_fields(recipe, equipment.get(recipe.id, []))
        photos = photo_groups[recipe.id]
        entry["photos"] = [
            ArchivePhoto(
                file=_file_name(photo.sha256), group=photo_group(photo.step_number, None),
                step_number=photo.step_number, position=photo.position, caption=photo.caption,
                is_cover=photo.is_cover,
            ).model_dump()
            for photo in photos
        ]
        files.update(photo.sha256 for photo in photos)
        entries.append(entry)

    manifest = {
        "format": FORMAT, "version": 1,
        "exported_at": datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z"),
        "recipes": entries,
    }
    if include_photos and not media.available():
        manifest["warnings"] = ["media_unavailable"]
    with ZipFile(output, "w", compression=ZIP_DEFLATED) as archive:
        archive.writestr("recipes.json", json.dumps(manifest, ensure_ascii=False).encode("utf-8"))
        for digest in sorted(files):
            try:
                archive.write(media.image_path(digest), _file_name(digest))
            except FileNotFoundError:
                raise APIError(404, "photo_not_found", "Recipe photo file not found") from None


def _inspect_archive(archive: ZipFile) -> None:
    total = 0
    names = set()
    for entry in archive.infolist():
        name = entry.filename
        mode = stat.S_IFMT(entry.external_attr >> 16)
        if name in names or name != entry.orig_filename or entry.flag_bits & 1:
            raise _bad_archive()
        names.add(name)
        if name == "photos/" and mode in (0, stat.S_IFDIR) and not entry.file_size:
            continue
        if mode not in (0, stat.S_IFREG) or (name != "recipes.json" and not _PHOTO_PATH.fullmatch(name)):
            raise _bad_archive()
        limit = MAX_JSON_BYTES if name == "recipes.json" else MAX_IMAGE_BYTES
        if entry.file_size > limit:
            raise too_large(limit)
        total += entry.file_size
        if total > MAX_ARCHIVE_BYTES:
            raise too_large(MAX_ARCHIVE_BYTES)
    if "recipes.json" not in names:
        raise _bad_archive()


def _read_manifest(stream: BinaryIO) -> list[ArchiveRecipe]:
    encoded = stream.read(MAX_JSON_BYTES + 1)
    if len(encoded) > MAX_JSON_BYTES:
        raise too_large(MAX_JSON_BYTES)
    try:
        data = json.loads(encoded.decode("utf-8"))
    except (ValueError, RecursionError):
        raise _invalid([_issue(None, "recipes", "json_invalid")]) from None
    if isinstance(data, dict) and type(data.get("version")) is int and data["version"] > 1:
        raise APIError(422, "import_version_unsupported", "Unsupported recipe format version", version=data["version"])
    if (not isinstance(data, dict) or data.get("format") != FORMAT or type(data.get("version")) is not int
            or data["version"] != 1 or not isinstance(data.get("recipes"), list)):
        raise _invalid([_issue(None, "recipes", "manifest_invalid")])
    entries = data["recipes"]
    if len(entries) > MAX_RECIPES:
        raise APIError(422, "import_too_large", "Too many recipes in the import", max_recipes=MAX_RECIPES)
    recipes = []
    errors = []
    for index, entry in enumerate(entries):
        try:
            if isinstance(entry, dict):
                entry = {key: value for key, value in entry.items() if key not in {"ai_draft_hash", "raw_markdown"}}
            recipes.append(ArchiveRecipe.model_validate(entry))
        except ValidationError as error:
            errors.extend(
                _issue(index, ".".join(map(str, item["loc"])) or "recipe", item["type"])
                for item in error.errors()
            )
        except APIError as error:
            if error.code != "equipment_unknown":
                raise
            errors.append(_issue(index, "equipment", error.code))
    if errors:
        raise _invalid(errors)
    return recipes


def _read_photo(archive: ZipFile | None, path: str) -> bytes:
    try:
        if archive is None:
            raise KeyError
        with archive.open(path) as image:
            data = image.read(MAX_IMAGE_BYTES + 1)
    except KeyError:
        raise APIError(422, "photo_file_missing") from None
    except _ZIP_ERRORS:
        raise APIError(422, "archive_invalid") from None
    if len(data) > MAX_IMAGE_BYTES:
        raise too_large(MAX_IMAGE_BYTES)
    return data


def _photo_errors(archive: ZipFile | None, recipe: ArchiveRecipe, index: int) -> list[dict]:
    errors = []
    steps = {step.step_number for step in recipe.steps}
    counts = Counter()
    if sum(photo.is_cover for photo in recipe.photos) > 1:
        errors.append(_issue(index, "photos", "photo_cover_invalid"))
    for position, photo in enumerate(recipe.photos):
        field = f"photos.{position}"
        if (photo.group == "gallery" and photo.step_number is not None
                or photo.group == "step" and photo.step_number not in steps):
            errors.append(_issue(index, field + ".step_number", "photo_group_invalid"))
        group = (photo.group, photo.step_number)
        counts[group] += 1
        if counts[group] == GROUP_LIMITS[photo.group] + 1:
            errors.append(_issue(index, field, "photo_limit_reached"))
        try:
            data = _read_photo(archive, photo.file)
        except APIError as error:
            if error.status_code != 422:
                raise
            errors.append(_issue(index, field + ".file", error.code))
            continue
        if _file_name(sha256(data).hexdigest()) != photo.file:
            errors.append(_issue(index, field + ".file", "photo_hash_invalid"))
        try:
            media.validate_image(data)
        except APIError as error:
            if error.status_code != 422:
                raise
            errors.append(_issue(index, field + ".file", error.code))
    return errors


def _title_key(title: str) -> str:
    return "".join(title.split()).casefold()


def _apply_import(db: Session, recipes: list[ArchiveRecipe], archive: ZipFile | None,
                  *, on_duplicate: str, dry_run: bool) -> ImportResult:
    errors = []
    for index, entry in enumerate(recipes):
        errors.extend(_photo_errors(archive, entry, index))
    if errors:
        raise _invalid(errors)

    existing = {}
    if on_duplicate == "skip":
        for recipe_id, title in db.execute(select(Recipe.id, Recipe.title).where(
            Recipe.source_type.in_(USER_SOURCES),
        ).order_by(Recipe.id)):
            existing.setdefault(_title_key(title), recipe_id)
    created = []
    skipped = []
    for index, entry in enumerate(recipes):
        existing_id = existing.get(_title_key(entry.title))
        if existing_id is not None:
            skipped.append(SkippedRecipe(index=index, existing_recipe_id=existing_id))
            continue
        recipe_id = None if dry_run else add_recipe(db, entry).id
        for position, photo in enumerate(entry.photos) if not dry_run else ():
            data = _read_photo(archive, photo.file)
            try:
                stored = media.store_image(data, preserve_jpeg=True)
                added = RecipePhoto(
                    recipe_id=recipe_id, origin="user", step_number=photo.step_number,
                    position=photo.position, caption=photo.caption, **asdict(stored),
                )
                db.add(added)
                if photo.is_cover:
                    db.flush()
                    choose_cover(db, recipe_id, added, audit=False)
            except APIError as error:
                if error.status_code >= 500:
                    raise
                raise _invalid([_issue(index, f"photos.{position}.file", error.code)]) from None
        created.append(CreatedRecipe(index=index, recipe_id=recipe_id, photo_count=len(entry.photos)))
    result = ImportResult(created=created, skipped=skipped)
    if not dry_run:
        db.commit()
    return result


@media.file_transaction(rollback_files=True)
@activity.audited()
def import_recipes(db: Session, upload: BinaryIO, *, packed: bool, dry_run: bool, on_duplicate: str,
                   member=None, operation_id=None) -> ImportResult:
    if not packed:
        return _apply_import(db, _read_manifest(upload), None, dry_run=dry_run, on_duplicate=on_duplicate)
    with ExitStack() as resources:
        try:
            archive = resources.enter_context(ZipFile(upload))
            _inspect_archive(archive)
            with archive.open("recipes.json") as manifest:
                recipes = _read_manifest(manifest)
        except _ZIP_ERRORS:
            raise _bad_archive() from None
        return _apply_import(db, recipes, archive, dry_run=dry_run, on_duplicate=on_duplicate)

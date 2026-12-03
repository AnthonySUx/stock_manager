"""Validated HowToCook translation files and their database-backed display data."""
from collections.abc import Iterable
from pathlib import Path, PurePosixPath
from typing import Annotated, Literal

from pydantic import BaseModel, ConfigDict, Field, StringConstraints, ValidationError, field_validator
from sqlalchemy import select
from sqlalchemy.orm import Session

from stock_manager.api.models import Recipe, RecipeTranslation

ROOT = Path(__file__).resolve().parents[1] / "data" / "recipe_translations"
Locale = Literal["ja", "en"]
Text = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1)]


class TranslatedIngredient(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)

    source_name: Text = Field(max_length=255)
    name: Text = Field(max_length=255)
    quantity: str | None = Field(max_length=100)
    unit: str | None = Field(max_length=50)

    def display_fields(self) -> dict:
        return {
            "ingredient_name": self.name, "quantity": self.quantity,
            "unit": self.unit, "source_name": self.source_name,
        }


class TranslationFile(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)

    source_path: str = Field(max_length=500)
    source_sha256: str = Field(pattern=r"^[0-9a-f]{64}$")
    locale: Locale
    translator: str = Field(max_length=120, pattern=r"^(human|ai:[^\s]+)$")
    reviewed: bool
    lexicon_version: int = Field(gt=0)
    title: Text = Field(max_length=255)
    steps: list[Text]
    ingredients: list[TranslatedIngredient]

    @field_validator("source_path")
    @classmethod
    def validate_path(cls, value: str) -> str:
        parts = value.split("/")
        if (len(parts) < 3 or parts[0] != "dishes" or any(p in {"", ".", ".."} for p in parts)
                or not value.endswith(".md") or "\\" in value):
            raise ValueError("expected a relative dishes/.../*.md path")
        return value

    def relative_path(self) -> Path:
        return Path(self.locale, PurePosixPath(self.source_path).with_suffix(".json"))

    def check_alignment(self, steps: Iterable, ingredient_names: Iterable[str]) -> None:
        check_alignment(self.steps, self.ingredients, steps, ingredient_names)


def check_alignment(translated_steps, translated_ingredients, steps, ingredient_names) -> None:
    if len(translated_steps) != len(list(steps)):
        raise ValueError("steps: count differs from source")
    names = list(ingredient_names)
    if len(translated_ingredients) != len(names):
        raise ValueError("ingredients: count differs from source")
    for i, (ingredient, name) in enumerate(zip(translated_ingredients, names)):
        if ingredient.source_name != name:
            raise ValueError(f"ingredients.{i}.source_name: differs from source")


def load_file(path: Path) -> TranslationFile:
    try:
        return TranslationFile.model_validate_json(path.read_bytes())
    except ValidationError as exc:
        fields = "; ".join(
            f"{'.'.join(map(str, error['loc'])) or '<document>'}: {error['msg']}" for error in exc.errors()
        )
        raise ValueError(f"{path}: {fields}") from None


def ordered_ingredients(rows):
    return sorted(rows, key=lambda row: (row.sort_order, row.id))


def active_translation(locale: str):
    return (
        RecipeTranslation.recipe_id == Recipe.id,
        RecipeTranslation.locale == locale,
        RecipeTranslation.source_sha256 == Recipe.source_sha256,
        Recipe.source_type == "howtocook",
        Recipe.space_id.is_(None),
    )


def load_translations(db: Session, ids: Iterable[int], locale: str) -> dict[int, RecipeTranslation]:
    ids = list(dict.fromkeys(ids))
    if locale not in ("en", "ja") or not ids:
        return {}
    return {
        row.recipe_id: row for row in db.scalars(
            select(RecipeTranslation).join(Recipe).where(
                RecipeTranslation.recipe_id.in_(ids), *active_translation(locale),
            )
        )
    }


def aligned_translation(translation: RecipeTranslation | None, ordered_rows) -> RecipeTranslation | None:
    if translation is not None and [row.ingredient_name for row in ordered_rows] == [
        item["source_name"] for item in translation.ingredients
    ]:
        return translation
    return None


def ingredients_by_id(translation: RecipeTranslation | None, rows) -> dict[int, TranslatedIngredient]:
    if translation is None:
        return {}
    ordered = ordered_ingredients(rows)
    if not aligned_translation(translation, ordered):
        return {}
    return {row.id: TranslatedIngredient.model_validate(item) for row, item in zip(ordered, translation.ingredients)}


def display_fields(locale: str, original: str, translation: RecipeTranslation | None) -> dict:
    if locale not in ("en", "ja"):
        return {}
    if translation is None:
        return {"translation": None}
    return {
        "title": translation.title, "title_original": original,
        "translation": {
            "locale": locale, "machine": translation.translator.startswith("ai:"), "reviewed": translation.reviewed,
        },
    }


def translate_ingredients(ingredients, translation):
    """Overlay response rows in source sort order without changing their identifiers."""
    if translation is None:
        return ingredients
    return [
        row.model_copy(update=TranslatedIngredient.model_validate(item).display_fields())
        for row, item in zip(ingredients, translation.ingredients)
    ]


def ingredient_names(translation) -> dict[str, str]:
    return {item["source_name"]: item["name"] for item in translation.ingredients} if translation else {}

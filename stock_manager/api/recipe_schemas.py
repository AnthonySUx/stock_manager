"""Pydantic schemas for recipe features."""
from datetime import datetime
from typing import Annotated, Literal, Optional
from urllib.parse import urlsplit
from uuid import UUID

from pydantic import AfterValidator, BaseModel, BeforeValidator, Field, field_validator, model_serializer, model_validator

from stock_manager.api.equipment import EquipmentCode, catalog_order, validate_equipment_codes

from stock_manager.api.photo_schemas import RecipeCover
from stock_manager.api.schemas import (
    SQL_INTEGER_MAX, ItemOwnerMember, ItemStatus, NonnegativeSQLInteger, PositiveStockQuantity,
    RestockItemResponse, SQLText, StrippedNonEmpty,
)

# Dish categories = HowToCook `dishes/<dir>` names (template excluded), so user
# recipes and imported ones share one vocabulary (#46).
RecipeCategory = Literal[
    "breakfast", "meat_dish", "vegetable_dish", "aquatic", "soup", "staple",
    "semi-finished", "dessert", "drink", "condiment",
]


# Machine fields in AI output are fixed English values; the app translates
# them for display (#65).
CookingMethod = Literal[
    "stir_fry", "steam", "boil", "braise", "stew", "pan_fry", "deep_fry",
    "roast", "bake", "grill", "cold_mix", "raw", "other",
]
CuisineGroup = Literal["chinese", "japanese", "korean", "western", "southeast_asian", "other"]
Difficulty = Literal["easy", "medium", "hard"]


class AIWarning(BaseModel):
    """A warning from an AI endpoint: a stable code plus parameters (#65).

    Codes and params: locale_fallback {requested}, draft_ai_generated,
    idea_dropped_malformed, idea_dropped_wrong_language {title},
    field_value_dropped {field, value}, quantity_dropped {ingredient},
    ingredient_dropped_malformed {index}, step_dropped_malformed {index}
    (index = 1-based position in the AI reply).
    """
    code: str
    params: dict[str, str] = {}


class IngredientSchema(BaseModel):
    ingredient_name: str
    normalized_name: Optional[str] = None
    quantity: Optional[str] = None
    unit: Optional[str] = None
    is_optional: bool = False
    is_seasoning: bool = False
    sort_order: int = 0

    model_config = {"from_attributes": True}


class IngredientInput(IngredientSchema):
    ingredient_name: StrippedNonEmpty = Field(max_length=255)
    normalized_name: str | None = Field(None, max_length=255)
    quantity: str | None = Field(None, max_length=100)
    unit: str | None = Field(None, max_length=50)
    sort_order: NonnegativeSQLInteger = 0


class TranslationMetadata(BaseModel):
    locale: Literal["ja", "en"]
    machine: bool
    reviewed: bool


class LocalizedTitle(BaseModel):
    title_original: str | None = None
    translation: TranslationMetadata | None = None

    @model_serializer(mode="wrap")
    def serialize_translation(self, handler):
        result = handler(self)
        # Keep the legacy JSON shape for Chinese responses.
        for field in ("title_original", "translation"):
            if field not in self.model_fields_set:
                result.pop(field, None)
        return result


class LocalizedIngredient(BaseModel):
    source_name: str | None = None

    @model_serializer(mode="wrap")
    def serialize_source_name(self, handler):
        result = handler(self)
        if self.source_name is None:
            result.pop("source_name", None)
        return result


class IngredientResponse(LocalizedIngredient, IngredientSchema):
    concept_id: str | None = None
    form_id: str | None = None

    @classmethod
    def from_row(cls, row, recipe_path: str | None = None) -> "IngredientResponse":
        from stock_manager.api.ingredient_lexicon import ingredient_match

        result = cls.model_validate(row)
        match = ingredient_match(row, recipe_path=recipe_path)
        if match:
            result.concept_id, result.form_id = match.concept_id, match.form_id
        return result


class StepSchema(BaseModel):
    step_number: int
    instruction: str


class StepInput(StepSchema):
    step_number: int = Field(ge=1, le=SQL_INTEGER_MAX)
    instruction: SQLText


class StepTimer(BaseModel):
    seconds: int
    min_seconds: int | None = None
    text: str


class StepResponse(StepSchema):
    timers: list[StepTimer] = Field(default_factory=list)


def _check_equipment_codes(value):
    if isinstance(value, list):
        validate_equipment_codes(
            code for group in value if isinstance(group, list) for code in group if isinstance(code, str)
        )
    return value


def _normalize_equipment(groups: list[list[EquipmentCode]]) -> list[list[EquipmentCode]]:
    ordered_groups = dict.fromkeys(tuple(catalog_order(group)) for group in groups)
    return [[EquipmentCode(code) for code in group] for group in ordered_groups]


EquipmentGroup = Annotated[list[EquipmentCode], Field(min_length=1, max_length=5)]
RecipeEquipmentInput = Annotated[
    list[EquipmentGroup],
    Field(max_length=10),
    BeforeValidator(_check_equipment_codes),
    AfterValidator(_normalize_equipment),
]


def _http_source(value: str) -> str:
    url = urlsplit(value)
    if url.scheme not in {"http", "https"} or not url.hostname or any(char.isspace() for char in value):
        raise ValueError("source_url must be an HTTP or HTTPS URL")
    return value


SourceURL = Annotated[str, Field(max_length=500), AfterValidator(_http_source)]


class RecipeCreate(BaseModel):
    title: str = Field(..., min_length=1, max_length=255)
    # Required for new recipes so Today Recommendations can place them in a scene.
    category: RecipeCategory
    description: SQLText | None = None
    difficulty: Optional[str] = Field(None, max_length=50)
    servings: Optional[str] = Field(None, max_length=50)
    cook_time_minutes: NonnegativeSQLInteger | None = None
    raw_markdown: SQLText | None = None
    source_url: SourceURL | None = None
    ingredients: list[IngredientInput] = Field(default_factory=list, max_length=200)
    steps: list[StepInput] = Field(default_factory=list, max_length=200)

    equipment: RecipeEquipmentInput = []

    ai_draft_hash: Optional[str] = Field(None, pattern="^[0-9a-f]{64}$")


class RecipeUpdate(BaseModel):
    title: Optional[str] = Field(None, min_length=1, max_length=255)
    category: Optional[RecipeCategory] = None
    description: SQLText | None = None
    difficulty: Optional[str] = Field(None, max_length=50)
    servings: Optional[str] = Field(None, max_length=50)
    cook_time_minutes: NonnegativeSQLInteger | None = None
    raw_markdown: SQLText | None = None
    source_url: SourceURL | None = None
    ingredients: list[IngredientInput] | None = Field(None, max_length=200)
    steps: list[StepInput] | None = Field(None, max_length=200)

    equipment: RecipeEquipmentInput | None = None

    @field_validator("title", "category", "equipment", mode="before")
    @classmethod
    def reject_null(cls, value, info):
        """Omit a field to keep it; null would clear a required value."""
        if value is None:
            raise ValueError(f"{info.field_name} cannot be null")
        return value


class RecipeResponse(LocalizedTitle, RecipeCover):
    created_by_member_id: int | None = None
    created_by: ItemOwnerMember | None = None
    id: int
    source_type: str
    source_name: str
    source_url: Optional[str] = None
    source_path: Optional[str] = None
    license_name: Optional[str] = None
    title: str
    category: Optional[str] = None
    description: Optional[str] = None
    difficulty: Optional[str] = None
    servings: Optional[str] = None
    cook_time_minutes: Optional[int] = None
    raw_markdown: Optional[str] = None
    is_user_created: bool = False
    base_recipe_id: Optional[int] = None
    is_favorite: bool = False
    has_been_cooked: bool = False
    ingredients: list[IngredientResponse] = []
    steps: list[StepResponse] = []
    equipment: list[list[str]] = []
    missing_equipment: list[list[str]] = []
    created_at: Optional[datetime] = None
    updated_at: Optional[datetime] = None

    model_config = {"from_attributes": True}


class RecipeSummary(LocalizedTitle, RecipeCover):
    created_by_member_id: int | None = None
    created_by: ItemOwnerMember | None = None
    id: int
    source_type: str
    source_name: str
    title: str
    category: Optional[str] = None
    difficulty: Optional[str] = None
    cook_time_minutes: Optional[int] = None
    is_user_created: bool = False
    base_recipe_id: Optional[int] = None
    is_favorite: bool = False
    has_been_cooked: bool = False
    ingredients: list[IngredientResponse] = []
    equipment: list[list[str]] = []
    missing_equipment: list[list[str]] = []
    created_at: Optional[datetime] = None
    updated_at: Optional[datetime] = None

    model_config = {"from_attributes": True}


class RecipeRecommendation(LocalizedTitle, RecipeCover):
    recipe_id: int
    title: str
    score: float = 0.0
    reason: Optional[str] = None
    matched_inventory_items: list[str] = []
    expiring_inventory_items: list[str] = []
    missing_ingredients: list[str] = []
    ingredients: list[IngredientResponse] = []
    is_favorite: bool = False
    is_new_suggestion: bool = False
    source_type: str = "howtocook"


class RecipeRecommendationResponse(BaseModel):
    source_notice: str = ""
    recommendations: list[RecipeRecommendation] = []


class SourceResponse(BaseModel):
    name: str
    url: str
    license: str
    notice: str


class ConsumeAllocation(BaseModel):
    item_id: int
    quantity: float


class ConsumePreviewItem(LocalizedIngredient):
    """Suggested stock allocations for one recipe ingredient."""
    ingredient_name: str
    item_id: int
    item_name: str
    available_quantity: float
    available_unit: str
    # The recipe amount as written ("500克"); shown to help the user decide.
    recipe_quantity: Optional[str] = None
    # Amount to deduct from the first matching batch, for existing clients.
    suggested_quantity: Optional[float] = None
    unit: str = ""  # stock unit, the unit the amount is deducted in
    allocations: list[ConsumeAllocation] = Field(default_factory=list)
    needs_user_input: bool = False
    status: ItemStatus = "active"
    current_expiration_date: Optional[str] = None
    confidence: str = "high"


class ConsumePreviewResponse(LocalizedTitle):
    """Preview of inventory items that would be consumed for a recipe."""
    recipe_id: int
    title: str
    suggestions: list[ConsumePreviewItem] = []
    unmatched_ingredients: list[str] = []


class CookPreviewRequest(BaseModel):
    recipe_ids: list[int] = Field(..., min_length=1, max_length=10)
    # 自己这次做饭已记的「正在用」不算别人占用。
    cook_id: UUID | None = None

    @field_validator("recipe_ids")
    @classmethod
    def validate_recipe_ids(cls, ids: list[int]) -> list[int]:
        if any(recipe_id <= 0 for recipe_id in ids):
            raise ValueError("recipe_ids must be positive")
        if len(set(ids)) != len(ids):
            raise ValueError("recipe_ids must be unique")
        return ids


class CookPreviewShortage(LocalizedIngredient):
    name: str
    unit: Optional[str] = None
    total_needed: Optional[float] = None
    total_available: float
    total_missing: Optional[float] = None
    # 家里有、但别人正在用的量。没有时不返回。
    total_in_use: Optional[float] = None
    recipe_ids: list[int]

    @model_serializer(mode="wrap")
    def serialize_in_use(self, handler):
        result = handler(self)
        for name in ("source_name", "total_in_use"):
            if getattr(self, name) is None:
                result.pop(name, None)
        return result


class CookPreviewResponse(BaseModel):
    recipes: list[ConsumePreviewResponse]
    shortages: list[CookPreviewShortage] = Field(default_factory=list)


class CookConsumeItem(BaseModel):
    """User-confirmed inventory consumption for a cooked recipe."""
    item_id: int
    quantity: PositiveStockQuantity
    ingredient_name: str = ""


class CookRecipeRequest(BaseModel):
    """Request body for marking a recipe as cooked and consuming inventory."""
    consume_items: list[CookConsumeItem] = []
    add_depleted_to_restock: bool = False
    meal_id: int | None = None
    notes: Optional[str] = None
    # 扣库存时一并去掉这次做饭里这道菜的「正在用」。
    cook_id: UUID | None = None
    dish_index: int | None = Field(default=None, ge=0, le=99)

    @model_validator(mode="after")
    def dish_needs_cook(self):
        if self.dish_index is not None and self.cook_id is None:
            raise ValueError("dish_index requires cook_id")
        return self


class CookConsumedItem(BaseModel):
    """Result of a single inventory consumption."""
    item_id: int
    item_name: str
    consumed_quantity: float
    remaining_quantity: float
    status: ItemStatus


class CookLine(BaseModel):
    """Outcome for one requested stock deduction."""

    item_id: int
    ingredient_name: str
    result: Literal["consumed", "skipped", "insufficient"]
    consumed_quantity: float | None = None
    requested: float | None = None
    available: float | None = None
    reason: Literal["item_not_found", "not_recipe_usable"] | None = None


class CookRecipeResponse(BaseModel):
    cooked_by_member_id: int | None = None
    cooked_by: ItemOwnerMember | None = None
    """Response after cooking a recipe and consuming inventory."""
    usage_history_id: int
    message: str
    recipe_id: int
    title: str
    consumed_items: list[CookConsumedItem] = []
    lines: list[CookLine] = []
    notes: Optional[str] = None

class SkippedRestockIngredient(BaseModel):
    name: str
    reason: Literal["already_pending"]
    marked_needed_now: bool | None = None


class MissingToRestockRequest(BaseModel):
    needed_now: bool = False


class MissingToRestockResponse(BaseModel):
    created: list[RestockItemResponse]
    skipped: list[SkippedRestockIngredient]


# ─── Explore Recipes ─────────────────────────────────────────────


class ExploreStructuredPreferences(BaseModel):
    """Structured preference fields for recipe exploration."""
    # When non-empty, only these inventory items are sent to the AI (#45).
    inventory_item_ids: list[int] = Field(default_factory=list, max_length=300)
    extra_ingredients: list[Annotated[str, Field(max_length=255)]] = Field(default_factory=list, max_length=50)
    flavors: list[Annotated[str, Field(max_length=100)]] = Field(default_factory=list, max_length=20)
    textures: list[Annotated[str, Field(max_length=100)]] = Field(default_factory=list, max_length=20)
    cuisine_group: Optional[str] = Field(None, max_length=100)
    cuisine: Optional[str] = Field(None, max_length=100)
    cooking_methods: list[Annotated[str, Field(max_length=100)]] = Field(default_factory=list, max_length=20)
    max_time_minutes: Optional[int] = None
    difficulty: Optional[str] = Field(None, max_length=100)
    prioritize_expiring: bool = True
    allow_missing_ingredients: bool = True


class ExploreRequest(BaseModel):
    """Request body for Explore Recipes."""
    mode: str = Field(..., pattern="^(structured|natural_language)$")
    structured: Optional[ExploreStructuredPreferences] = None
    natural_language: Optional[str] = Field(None, max_length=2000)
    # Output language (zh-CN, en, ja). Omitted: household setting, then
    # Accept-Language, then zh-CN (#65).
    locale: Optional[str] = Field(None, max_length=35)

    @model_validator(mode="after")
    def check_mode_matches_payload(self):
        """`mode` decides which input is used; the other one must be empty (#45)."""
        text = (self.natural_language or "").strip()
        if self.mode == "structured":
            if self.structured is None:
                raise ValueError("mode 'structured' requires 'structured'")
            if text:
                raise ValueError("mode 'structured' does not accept 'natural_language'")
        else:
            if not text:
                raise ValueError("mode 'natural_language' requires non-empty 'natural_language'")
            if self.structured is not None:
                raise ValueError("mode 'natural_language' does not accept 'structured'")
            self.natural_language = text
        return self


class ExploreIdea(LocalizedTitle):
    """A single cooking idea returned from Explore Recipes."""
    idea_id: str = ""
    title: str
    description: Optional[str] = None
    source_type: str = "ai_idea"  # ai_idea | existing_recipe
    recipe_id: Optional[int] = None
    matched_ingredients: list[str] = []
    expiring_ingredients: list[str] = []
    missing_ingredients: list[str] = []
    flavors: list[str] = []
    textures: list[str] = []
    cuisine_group: Optional[CuisineGroup] = None
    cuisine: Optional[str] = None
    cooking_method: Optional[CookingMethod] = None
    estimated_time_minutes: Optional[int] = None
    reason: Optional[str] = None
    can_expand_to_recipe: bool = True


class ExploreResponse(BaseModel):
    """Response from Explore Recipes."""
    mode: str  # ai
    input_mode: str  # structured | natural_language
    locale: str  # the language the AI text was generated in (#65)
    ideas: list[ExploreIdea] = []
    warnings: list[AIWarning] = []


class ExpandIdea(BaseModel):
    """An idea sent by a client for expansion."""
    idea_id: str = Field("", max_length=100)
    title: str = Field(max_length=255)
    description: Optional[str] = Field(None, max_length=1000)
    source_type: str = Field("ai_idea", max_length=100)
    recipe_id: Optional[int] = None
    matched_ingredients: list[Annotated[str, Field(max_length=255)]] = Field(default_factory=list, max_length=50)
    expiring_ingredients: list[Annotated[str, Field(max_length=255)]] = Field(default_factory=list, max_length=50)
    missing_ingredients: list[Annotated[str, Field(max_length=255)]] = Field(default_factory=list, max_length=50)
    flavors: list[Annotated[str, Field(max_length=255)]] = Field(default_factory=list, max_length=50)
    textures: list[Annotated[str, Field(max_length=255)]] = Field(default_factory=list, max_length=50)
    cuisine_group: Optional[CuisineGroup] = None
    cuisine: Optional[str] = Field(None, max_length=100)
    cooking_method: Optional[CookingMethod] = None
    estimated_time_minutes: Optional[int] = None
    reason: Optional[str] = Field(None, max_length=1000)
    can_expand_to_recipe: bool = True


class ExpandRequest(BaseModel):
    """Request body for expanding an idea into a recipe draft."""
    idea: ExpandIdea
    # Output language (zh-CN, en, ja). Omitted: household setting, then
    # Accept-Language, then zh-CN (#65).
    locale: Optional[str] = Field(None, max_length=35)


class RecipeDraft(BaseModel):
    """An AI recipe draft, not saved (#65, #66 part 4).

    Same fields as RecipeCreate except that `category` may be null: the user
    picks one before saving. Missing values stay null; there are no
    invented defaults.
    """
    title: str
    category: Optional[RecipeCategory] = None
    description: Optional[str] = None
    difficulty: Optional[Difficulty] = None
    servings: Optional[str] = None
    cook_time_minutes: Optional[int] = None
    raw_markdown: Optional[str] = None
    source_url: SourceURL | None = None
    ingredients: list[IngredientSchema] = []
    steps: list[StepSchema] = []
    equipment: list[list[str]] = []

    @model_serializer(mode="wrap")
    def serialize_source(self, serialize):
        draft = serialize(self)
        if self.source_url is None:
            draft.pop("source_url", None)
        return draft


class ExpandResponse(BaseModel):
    """Response from expanding an idea into a recipe draft."""
    recipe_draft: RecipeDraft
    draft_hash: str
    locale: str
    warnings: list[AIWarning] = []


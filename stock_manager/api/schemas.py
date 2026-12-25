"""Pydantic schemas for request/response validation."""

from datetime import date, datetime
from decimal import Decimal
from typing import Annotated, Literal, Optional

from pydantic import (
    AfterValidator,
    AliasChoices,
    BaseModel,
    BeforeValidator,
    Field,
    computed_field,
    field_validator,
    model_validator,
)

from stock_manager.api.cross_space import CrossSpaceRequest
from stock_manager.api.errors import APIError
from stock_manager.api.quantity import quantize_stock_quantity


ItemStatus = Literal["active", "expiring soon", "expired", "consumed", "moved"]
RestockStatus = Literal["pending", "done"]
RestockUnitSource = Literal["stored", "localized"]
PositiveQuantity = Annotated[float, Field(gt=0, allow_inf_nan=False)]


SQL_INTEGER_MAX = 2**31 - 1
SQLInteger = Annotated[int, Field(ge=-(2**31), le=SQL_INTEGER_MAX)]
NonnegativeSQLInteger = Annotated[int, Field(ge=0, le=SQL_INTEGER_MAX)]
StrictPositiveSQLInteger = Annotated[int, Field(strict=True, ge=1, le=SQL_INTEGER_MAX)]


def _validate_stock_quantity(value: Decimal) -> Decimal:
    quantity = quantize_stock_quantity(value)
    if quantity <= 0:
        raise ValueError("Quantity must be positive after rounding to three decimal places")
    return quantity


PositiveStockQuantity = Annotated[
    Decimal, Field(gt=0, allow_inf_nan=False), AfterValidator(_validate_stock_quantity)
]


def _check_text_bytes(value: str) -> str:
    if len(value.encode("utf-8")) > 65535:
        raise ValueError("Text must fit in 65535 UTF-8 bytes")
    return value


SQLText = Annotated[str, Field(max_length=65535), AfterValidator(_check_text_bytes)]


def _strip_text(value):
    return value.strip() if isinstance(value, str) else value


def _normalize_product_label(value):
    return (value.strip() or None) if isinstance(value, str) else value


ProductLabel = Annotated[
    Annotated[str, Field(max_length=100)] | None, BeforeValidator(_normalize_product_label)
]


StrippedNonEmpty = Annotated[str, BeforeValidator(_strip_text), Field(min_length=1)]
OwnerText = Annotated[str, BeforeValidator(_strip_text), Field(max_length=100)]


# ─── Date fields (issue #43) ──────────────────────────────────────

INFINITE = "infinite"


def _check_date(value: str) -> str:
    """Accept a real calendar date in YYYY-MM-DD form."""
    try:
        parsed = date.fromisoformat(value)
    except (TypeError, ValueError):
        raise ValueError("must be a valid date in YYYY-MM-DD format")
    if len(value) != 10 or parsed.isoformat() != value:
        raise ValueError("must be a valid date in YYYY-MM-DD format")
    return value


def _check_date_or_infinite(value: str) -> str:
    """Accept YYYY-MM-DD or the literal 'infinite' (never expires)."""
    if value == INFINITE:
        return value
    try:
        return _check_date(value)
    except ValueError:
        raise ValueError("must be a valid date in YYYY-MM-DD format or 'infinite'")


DateStr = Annotated[str, AfterValidator(_check_date)]
ExpirationStr = Annotated[str, AfterValidator(_check_date_or_infinite)]
StoredDateStr = Annotated[str, Field(max_length=10), AfterValidator(_check_date)]
StoredExpirationStr = Annotated[str, Field(max_length=10), AfterValidator(_check_date_or_infinite)]


# ─── Categories ───────────────────────────────────────────────────

RecipeUsage = Literal["always", "conditional", "never"]


ShelfLifeDays = Annotated[int, Field(ge=1, le=3650, strict=True)]


class CategoryCreate(BaseModel):
    name: str = Field(..., min_length=1, max_length=100)
    parent_id: Optional[int] = None
    recipe_usage: Optional[RecipeUsage] = None
    default_shelf_life_days: Optional[ShelfLifeDays] = None
    sort_order: SQLInteger = 0


class CategoryUpdate(BaseModel):
    name: Optional[str] = Field(None, min_length=1, max_length=100)
    parent_id: Optional[int] = None
    recipe_usage: Optional[RecipeUsage] = None
    default_shelf_life_days: Optional[ShelfLifeDays] = None
    sort_order: SQLInteger | None = None


class CategoryResponse(BaseModel):
    id: int
    name: str
    slug: str
    parent_id: Optional[int] = None
    recipe_usage: RecipeUsage
    default_shelf_life_days: Optional[int] = None
    is_system: bool
    sort_order: int
    created_at: Optional[datetime] = None
    updated_at: Optional[datetime] = None

    model_config = {"from_attributes": True}


class CategoryTreeResponse(CategoryResponse):
    children: list["CategoryTreeResponse"] = []


# ─── Stock Items ─────────────────────────────────────────────────


class ItemPreferences(BaseModel):
    daily_usage: Decimal | None = Field(default=None, ge=0, max_digits=12, decimal_places=3)
    low_stock_days: int | None = Field(default=None, strict=True, ge=0, le=2**31 - 1)
    restock_quantity: Decimal | None = Field(default=None, gt=0, max_digits=12, decimal_places=3)
    plan_priority: bool = Field(default=False, strict=True)

    @field_validator("daily_usage", "restock_quantity", mode="before")
    @classmethod
    def require_number(cls, value):
        if value is not None and (isinstance(value, bool) or not isinstance(value, (int, float, Decimal))):
            raise ValueError("Expected a number")
        return value


class ItemCreate(ItemPreferences):
    name: StrippedNonEmpty = Field(..., max_length=255)
    label: ProductLabel = None
    category_id: int = Field(..., gt=0)
    owner: OwnerText = ""
    owner_member_id: int | None = None
    # Defaults to today in the household timezone; filled in by the router
    # because a schema default cannot read settings (#65).
    purchase_date: Optional[StoredDateStr] = None
    quantity_value: PositiveStockQuantity
    quantity_unit: str = Field(..., min_length=1, max_length=50)
    location: StrippedNonEmpty = Field(..., max_length=100)
    unopened_expiration_date: StoredExpirationStr = Field(..., min_length=1)
    opened_expiration_date: Optional[StoredExpirationStr] = None
    opened_date: Optional[StoredDateStr] = None
    current_expiration_date: Optional[StoredExpirationStr] = None
    status: Optional[str] = None
    notes: SQLText | None = None


ExpectedQuantity = Annotated[
    Decimal, Field(ge=0, allow_inf_nan=False), AfterValidator(quantize_stock_quantity),
]


class ItemUpdate(ItemPreferences):
    expected_quantity_value: ExpectedQuantity | None = None
    expected_quantity_unit: str | None = Field(default=None, max_length=50)
    name: Optional[StrippedNonEmpty] = Field(None, max_length=255)
    label: ProductLabel = None
    category_id: Optional[int] = Field(None, gt=0)
    owner: OwnerText | None = None
    owner_member_id: int | None = None
    purchase_date: Optional[StoredDateStr] = None
    quantity_value: Optional[PositiveStockQuantity] = None
    quantity_unit: Optional[str] = Field(None, min_length=1, max_length=50)
    location: Optional[StrippedNonEmpty] = Field(None, max_length=100)
    unopened_expiration_date: Optional[StoredExpirationStr] = None
    opened_expiration_date: Optional[StoredExpirationStr] = None
    opened_date: Optional[StoredDateStr] = None
    current_expiration_date: Optional[StoredExpirationStr] = None
    notes: SQLText | None = None

    @model_validator(mode="before")
    @classmethod
    def reject_status(cls, data):
        if isinstance(data, dict) and "status" in data:
            raise APIError(422, "item_status_readonly", "Item status is read-only")
        return data

    # Omitting a field leaves it unchanged; sending null for a NOT NULL
    # column is rejected with 422 instead of failing in the database.
    @field_validator(
        "name", "category_id", "owner", "purchase_date", "quantity_value", "expected_quantity_value",
        "quantity_unit", "expected_quantity_unit", "location", "unopened_expiration_date",
        "current_expiration_date",
        mode="before",
    )
    @classmethod
    def reject_null_for_required(cls, value, info):
        if value is None:
            raise ValueError(f"{info.field_name} cannot be null")
        return value


class MoveRequest(CrossSpaceRequest):
    quantity_value: Decimal | None = Field(default=None, allow_inf_nan=False)
    location: StrippedNonEmpty = Field(max_length=100)
    category_id: int | None = None
    owner_member_id: int | None = None


class ConsumeRequest(BaseModel):
    quantity: PositiveStockQuantity
    add_to_restock: bool = False
    expected_quantity_value: ExpectedQuantity | None = None
    expected_quantity_unit: str | None = Field(default=None, max_length=50)

    @field_validator("expected_quantity_value", "expected_quantity_unit", mode="before")
    @classmethod
    def reject_null_for_required(cls, value, info):
        if value is None:
            raise ValueError(f"{info.field_name} cannot be null")
        return value


class ItemOwnerMember(BaseModel):
    id: int
    name: str
    color: str
    archived: bool

    model_config = {"from_attributes": True}


class ItemInUse(BaseModel):
    """某次做饭正在用这份库存的多少（#282）。"""

    cook_id: str
    member_id: int | None
    member: ItemOwnerMember | None
    quantity: float
    expires_at: datetime

    model_config = {"from_attributes": True}


class ItemResponse(BaseModel):
    id: int
    created_by_member_id: int | None = None
    created_by: ItemOwnerMember | None = None
    name: str
    label: ProductLabel = None
    category_id: int
    category: CategoryResponse
    owner: str = Field(validation_alias=AliasChoices("display_owner", "owner"))
    owner_member_id: int | None = None
    owner_member: ItemOwnerMember | None = None
    purchase_date: str
    quantity_value: float
    daily_usage: float | None
    low_stock_days: int | None
    restock_quantity: float | None
    plan_priority: bool
    quantity_unit: str
    location: str
    unopened_expiration_date: str
    opened_expiration_date: Optional[str] = None
    opened_date: Optional[str] = None
    current_expiration_date: str
    status: ItemStatus
    notes: Optional[str] = None
    created_at: Optional[datetime] = None
    updated_at: Optional[datetime] = None
    # 数量不变，只提示谁在用。合计可能超过现有数量。
    in_use: list[ItemInUse] = Field(default_factory=list)

    model_config = {"from_attributes": True}


# ─── Restock Items ───────────────────────────────────────────────


class RestockItemCreate(BaseModel):
    name: StrippedNonEmpty = Field(..., max_length=255)
    label: ProductLabel = None
    category_id: Optional[int] = Field(None, gt=0)
    quantity_value: Optional[PositiveStockQuantity] = None
    quantity_unit: Optional[str] = Field(None, max_length=50)
    unit_source: RestockUnitSource | None = None
    source_item_id: Optional[int] = Field(None, gt=0)
    notes: SQLText | None = None
    needed_now: bool = False


class RestockItemUpdate(BaseModel):
    expected_quantity_value: ExpectedQuantity | None = None
    expected_quantity_unit: str | None = Field(None, max_length=50)
    needed_now: bool = False
    name: Optional[StrippedNonEmpty] = Field(None, max_length=255)
    label: ProductLabel = None
    category_id: Optional[int] = Field(None, gt=0)
    quantity_value: Optional[PositiveStockQuantity] = None
    quantity_unit: Optional[str] = Field(None, max_length=50)
    unit_source: RestockUnitSource | None = None
    notes: SQLText | None = None

    @model_validator(mode="before")
    @classmethod
    def reject_status(cls, data):
        if isinstance(data, dict) and "status" in data:
            raise APIError(422, "restock_status_readonly", "Restock status is read-only")
        return data

    @field_validator("name", mode="before")
    @classmethod
    def reject_null_name(cls, value):
        if value is None:
            raise ValueError("name cannot be null")
        return value


class RestockDoneRequest(BaseModel):
    purchased_quantity: PositiveStockQuantity
    expected_quantity_value: ExpectedQuantity | None = None
    expected_quantity_unit: str | None = Field(None, max_length=50)
    remaining_action: Literal["keep", "drop"] | None = None
    # Fields for adding to stock
    category_id: Optional[int] = Field(None, gt=0)
    owner: OwnerText | None = None
    owner_member_id: int | None = None
    purchase_date: Optional[StoredDateStr] = None
    location: Annotated[str, BeforeValidator(_strip_text), Field(max_length=100)] | None = None
    unopened_expiration_date: Optional[StoredExpirationStr] = None
    opened_expiration_date: Optional[StoredExpirationStr] = None
    opened_date: Optional[StoredDateStr] = None


class RestockDoneResponse(BaseModel):
    message: str
    status: RestockStatus
    remaining_quantity: float
    stock_item_id: int


StockDraftBasis = Literal["restock_item", "source_item", "last_same_name", "today", "none"]


class StockDraftResponse(BaseModel):
    purchased_quantity: float | None
    category_id: int | None
    owner: str | None
    owner_member_id: int | None
    location: str | None
    purchase_date: DateStr
    unopened_expiration_date: ExpirationStr | None
    opened_expiration_date: ExpirationStr | None
    basis: dict[str, StockDraftBasis]


class RestockItemResponse(BaseModel):
    id: int
    created_by_member_id: int | None = None
    created_by: ItemOwnerMember | None = None
    name: str
    label: ProductLabel = None
    category_id: Optional[int] = None
    category: Optional[CategoryResponse] = None
    quantity_value: Optional[float] = None
    quantity_unit: Optional[str] = None
    unit_source: RestockUnitSource | None = "stored"
    source_item_id: Optional[int] = None
    status: RestockStatus
    notes: Optional[str] = None
    created_at: Optional[datetime] = None
    done_at: Optional[datetime] = None
    shopping_checked_at: Optional[datetime] = None
    needed_now_at: datetime | None = None
    stocked_today_item_ids: list[int] = Field(default_factory=list)
    note_photo_count: int = 0

    model_config = {"from_attributes": True}

    @field_validator("unit_source")
    @classmethod
    def default_stored_unit_source(cls, value: RestockUnitSource | None) -> RestockUnitSource:
        return "stored" if value is None else value

    @computed_field
    @property
    def shopping_checked(self) -> bool:
        return self.shopping_checked_at is not None

    @computed_field
    @property
    def needed_now(self) -> bool:
        return self.status == "pending" and self.needed_now_at is not None


class RestockDuplicateCandidate(RestockItemResponse):
    # same_name: equal after trimming and case folding; synonym: same synonym group.
    match_reason: Literal["same_name", "synonym"]


class RestockDuplicatesResponse(BaseModel):
    query: str
    normalized_name: str
    candidates: list[RestockDuplicateCandidate]


class ConsumeResponse(ItemResponse):
    restock_item: RestockItemResponse | None = None


# ─── Settings ────────────────────────────────────────────────────


# `default_database` was removed in #49: the API always uses MySQL. Old
# clients that still send it are not rejected; the field is ignored.
MAX_REMINDER_DAYS = 365


class SettingResponse(BaseModel):
    expiration_reminder_days: str
    # null = not set: the locale follows the device (Accept-Language) and
    # "today" uses the server's local date (#65).
    default_locale: Optional[str] = None
    default_timezone: Optional[str] = None
    kitchen_equipment: list[str] = []
    kitchen_equipment_configured: bool = False


class SettingUpdate(BaseModel):
    kitchen_equipment: list[str] | None = None

    # Whole days, 0-365, as a number or a numeric string. Stored and returned
    # as a string. Invalid values are a 422 (they used to become 2 silently).
    expiration_reminder_days: Optional[str] = None

    @field_validator("expiration_reminder_days", mode="before")
    @classmethod
    def check_reminder_days(cls, value):
        if value is None:
            return None
        # str() first: True, 1.5 and lists all fail the digit check below.
        text = str(value).strip()
        if not text.isascii() or not text.isdigit():
            raise ValueError("expiration_reminder_days must be a whole number of days")
        days = int(text)
        if days > MAX_REMINDER_DAYS:
            raise ValueError(f"expiration_reminder_days must be between 0 and {MAX_REMINDER_DAYS}")
        return str(days)

    # A supported locale (zh-CN, en, ja; tags such as "zh-Hans" or "en-US" are
    # normalized) or an IANA timezone name. "" clears the setting.
    default_locale: Optional[str] = None
    default_timezone: Optional[str] = None

    @field_validator("default_locale", mode="before")
    @classmethod
    def check_locale(cls, value):
        from stock_manager.api.localization import SUPPORTED_LOCALES, normalize_locale

        if value is None:
            return None
        if not isinstance(value, str):
            raise ValueError("default_locale must be a string")
        if not value.strip():
            return ""
        locale = normalize_locale(value)
        if locale is None:
            raise ValueError(f"default_locale must be one of {', '.join(SUPPORTED_LOCALES)}")
        return locale

    @field_validator("default_timezone", mode="before")
    @classmethod
    def check_timezone(cls, value):
        from stock_manager.api.localization import validate_timezone

        if value is None:
            return None
        if not isinstance(value, str):
            raise ValueError("default_timezone must be a string")
        if not value.strip():
            return ""
        return validate_timezone(value)


# ─── Generic ─────────────────────────────────────────────────────


class MessageResponse(BaseModel):
    message: str


class HealthResponse(BaseModel):
    status: str
    version: str


CategoryTreeResponse.model_rebuild()

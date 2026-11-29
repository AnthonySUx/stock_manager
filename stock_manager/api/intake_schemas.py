"""Request and response contracts for AI-assisted stock intake."""

from typing import Annotated, Literal

from pydantic import BaseModel, Field, model_serializer

from stock_manager.api.recipe_schemas import AIWarning
from stock_manager.api.receipt_schemas import ReceiptCandidateFields, ReceiptSpecificity
from stock_manager.api.schemas import DateStr, ExpirationStr, PositiveQuantity, ProductLabel

MAX_DRAFT_ITEMS = 100
MAX_TEXT_LENGTH = 4000
MAX_IMAGES = 8
MAX_IMAGE_BYTES = 5 * 1024 * 1024
OPENED_DATE_FIELDS = ("opened_date", "opened_expiration_date")

ExpirationSource = Literal["printed", "stated", "estimated", "none"]
ImageKind = Literal["receipt", "product_closeup", "product_overview"]
InputKind = Literal["text", ImageKind]
RestockAction = Literal["done", "partial", "none"]
DeleteReason = Literal["user_requested", "duplicate", "non_product_line"]
QuestionCode = Literal["ambiguous_target", "ambiguous_quantity", "ambiguous_date"]
EditableField = Literal[
    "name", "label", "quantity_value", "quantity_unit", "category_id", "owner", "location",
    "purchase_date", "unopened_expiration_date", "suggested_unopened_expiration_date",
    "expiration_source", "notes", "matched_restock_id",
]
TemporaryId = Annotated[str, Field(pattern=r"^cand_[0-9a-f]{8}$")]
Confidence = Annotated[float, Field(ge=0, le=1)]


class CandidateSource(BaseModel):
    input_kind: InputKind
    image_index: int | None = Field(None, ge=0)
    product_image_index: int | None = Field(None, ge=0, strict=True)
    span: str | None = Field(None, max_length=200)

    @model_serializer(mode="wrap")
    def serialize_product_image(self, serialize):
        result = serialize(self)
        if self.product_image_index is None:
            result.pop("product_image_index", None)
        return result


class IntakeCandidate(ReceiptCandidateFields):
    temporary_id: TemporaryId
    name: str | None = Field(None, max_length=255)
    label: ProductLabel = None
    raw_name: str | None = Field(None, max_length=255)
    quantity_value: PositiveQuantity | None = None
    quantity_unit: str | None = Field(None, max_length=50)
    category_id: int | None = Field(None, gt=0)
    owner: str | None = Field(None, max_length=100)
    location: str | None = Field(None, max_length=100)
    purchase_date: DateStr | None = None
    unopened_expiration_date: ExpirationStr | None = None
    opened_date: DateStr | None = None
    opened_expiration_date: ExpirationStr | None = None
    suggested_unopened_expiration_date: DateStr | None = None
    expiration_source: ExpirationSource = "none"
    confidence: Confidence
    field_confidence: dict[EditableField, Confidence] = Field(default_factory=dict)
    warnings: list[AIWarning] = Field(default_factory=list)
    source: CandidateSource
    matched_restock_id: int | None = Field(None, gt=0)
    restock_action: RestockAction | None = None
    notes: str | None = None

    @model_serializer(mode="wrap")
    def serialize_optional_fields(self, serialize):
        result = serialize(self)
        for field in OPENED_DATE_FIELDS:
            if getattr(self, field) is None:
                result.pop(field, None)
        if self.source.input_kind != "receipt":
            for field in ReceiptCandidateFields.model_fields:
                if getattr(self, field) is None:
                    result.pop(field, None)
        return result


class TextInput(BaseModel):
    type: Literal["text"]
    text: str


class IntakeDraft(BaseModel):
    items: list[IntakeCandidate]


class IntakeContext(BaseModel):
    locale: str | None = None
    timezone: str | None = None
    purchase_date: DateStr | None = None


class ParseDraftRequest(BaseModel):
    draft: IntakeDraft
    context: IntakeContext = Field(default_factory=IntakeContext)


class ParseRequest(ParseDraftRequest):
    input: TextInput


class SourcedOperation(BaseModel):
    source: CandidateSource | None = None

    @model_serializer(mode="wrap")
    def serialize_source(self, serialize):
        result = serialize(self)
        # Text responses retain their existing operation shape.
        if self.source is None:
            result.pop("source", None)
        return result


class AddOperation(SourcedOperation):
    op: Literal["add"]
    candidate: IntakeCandidate


class UpdateOperation(SourcedOperation):
    op: Literal["update"]
    temporary_id: TemporaryId
    changes: dict[EditableField | Literal["restock_action"], str | float | int | None]


class DeleteOperation(SourcedOperation):
    op: Literal["delete"]
    temporary_id: TemporaryId
    reason_code: DeleteReason


class ClarifyOperation(SourcedOperation):
    op: Literal["clarify"]
    temporary_ids: list[TemporaryId]
    question_code: QuestionCode
    question: str


IntakeOperation = Annotated[
    AddOperation | UpdateOperation | DeleteOperation | ClarifyOperation,
    Field(discriminator="op"),
]


class UnmatchedRestockItem(BaseModel):
    id: int
    name: str
    quantity_value: float | None
    quantity_unit: str | None


class ParseResponse(BaseModel):
    operations: list[IntakeOperation]
    unparsed_fragments: list[str]
    locale: str
    warnings: list[AIWarning]
    unmatched_restock: list[UnmatchedRestockItem]


class ConfirmDefaults(BaseModel):
    owner: str | None = None
    owner_member_id: int | None = None
    location: str | None = None


class ConfirmItem(BaseModel):
    temporary_id: TemporaryId
    name: str | None = None
    label: ProductLabel = None
    category_id: int | None = None
    quantity_value: float | None = None
    quantity_unit: str | None = None
    purchase_date: str | None = None
    unopened_expiration_date: str | None = None
    opened_expiration_date: str | None = None
    opened_date: str | None = None
    owner: str | None = None
    owner_member_id: int | None = None
    location: str | None = None
    notes: str | None = None
    raw_name: str | None = Field(None, max_length=255)
    store_name: str | None = Field(None, max_length=255)
    specificity: ReceiptSpecificity | None = None
    matched_restock_id: int | None = None
    restock_action: RestockAction | None = None


class ConfirmRequest(BaseModel):
    defaults: ConfirmDefaults = Field(default_factory=ConfirmDefaults)
    items: list[ConfirmItem] = Field(min_length=1, max_length=MAX_DRAFT_ITEMS)


class ConfirmedItem(BaseModel):
    temporary_id: TemporaryId
    item_id: int


class ConfirmResponse(BaseModel):
    created: list[ConfirmedItem]
    restock_done: list[int]
    restock_partial: list[int]
    warnings: list[AIWarning]

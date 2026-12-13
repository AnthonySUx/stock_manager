"""Request and response models for household meal plans."""

from datetime import date, datetime
from typing import Annotated, Literal, get_args

from pydantic import BaseModel, Field, StringConstraints, computed_field, field_validator, model_validator

from stock_manager.api.cross_space import CrossSpaceRequest
from stock_manager.api.errors import APIError
from stock_manager.api.schemas import DateStr

MealSlot = Literal["breakfast", "lunch", "afternoon_tea", "dinner", "late_night"]
MEAL_SLOTS = get_args(MealSlot)
MealStatus = Literal["planned", "done", "skipped"]
NewMealStatus = Literal["planned", "done"]
EntryText = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=100)]
MealNote = Annotated[str, Field(max_length=200)]


class MealEntryInput(BaseModel):
    recipe_id: int | None = None
    text: EntryText | None = None

    @model_validator(mode="after")
    def check_content(self):
        if (self.recipe_id is None) == (self.text is None):
            raise APIError(422, "meal_entry_invalid", "Supply either recipe_id or text")
        return self


class MealCreate(BaseModel):
    date: DateStr
    status: NewMealStatus = "planned"
    slot: MealSlot
    note: MealNote | None = None
    entries: list[MealEntryInput] = Field(default_factory=list, max_length=20)


class MealCopy(CrossSpaceRequest):
    status: MealStatus = "done"


class MealUpdate(BaseModel):
    date: DateStr | None = None
    slot: MealSlot | None = None
    note: MealNote | None = None

    @field_validator("date", "slot")
    @classmethod
    def reject_null(cls, value):
        if value is None:
            raise ValueError("Omit the field to keep its current value")
        return value


class MealEntryOrder(BaseModel):
    entry_ids: list[int]


class MealStatusUpdate(BaseModel):
    status: MealStatus


VoteValue = Literal["want", "neutral", "not_want"]


class VoteInput(BaseModel):
    value: VoteValue


class VoteResponse(BaseModel):
    member_id: int
    value: VoteValue
    updated_at: datetime
    member_archived: bool

    model_config = {"from_attributes": True}


class VotedResponse(BaseModel):
    votes: list[VoteResponse]

    @computed_field
    @property
    def vote_counts(self) -> dict[VoteValue, int]:
        counts = dict.fromkeys(get_args(VoteValue), 0)
        for vote in self.votes:
            counts[vote.value] += 1
        return counts


class MealEntryResponse(VotedResponse):
    id: int
    position: int
    recipe_id: int | None
    text: str | None
    title: str
    last_cooked_on: date | None = None
    # Cooked as part of this meal (a cook with this meal_id). last_cooked_on is the recipe's, not the meal's.
    cooked: bool = False

    model_config = {"from_attributes": True}


class MealResponse(BaseModel):
    id: int
    date: date
    slot: MealSlot
    status: MealStatus
    note: str | None
    created_by_member_id: int | None
    created_at: datetime
    updated_at: datetime
    entries: list[MealEntryResponse]

    model_config = {"from_attributes": True}

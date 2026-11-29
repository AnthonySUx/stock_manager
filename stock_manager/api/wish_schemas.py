"""Request and response models for meal wishes."""

from datetime import date, datetime
from typing import Literal

from pydantic import BaseModel, model_validator

from stock_manager.api.errors import APIError
from stock_manager.api.meal_schemas import EntryText, MealSlot, VotedResponse
from stock_manager.api.schemas import DateStr

WishStatus = Literal["open", "planned", "dismissed"]


class WishCreate(BaseModel):
    recipe_id: int | None = None
    text: EntryText | None = None
    target_date: DateStr | None = None
    target_slot: MealSlot | None = None

    @model_validator(mode="after")
    def check_content(self):
        if (self.recipe_id is None) == (self.text is None):
            raise APIError(422, "wish_entry_invalid", "Supply either recipe_id or text")
        return self


class WishPlan(BaseModel):
    meal_id: int | None = None
    date: DateStr | None = None
    slot: MealSlot | None = None

    @model_validator(mode="after")
    def check_target(self):
        existing = self.meal_id is not None and self.date is None and self.slot is None
        new = self.meal_id is None and self.date is not None and self.slot is not None
        if not (existing or new):
            raise ValueError("Supply either meal_id or both date and slot")
        return self


class WishResponse(VotedResponse):
    id: int
    recipe_id: int | None
    text: str | None
    title: str
    last_cooked_on: date | None = None
    target_date: date | None
    target_slot: MealSlot | None
    proposed_by_member_id: int
    status: WishStatus
    meal_id: int | None
    created_at: datetime
    past_target: bool = False

    model_config = {"from_attributes": True}

"""Read models for the household calendar."""

from datetime import date
from typing import Annotated, Literal

from pydantic import BaseModel, Field

from stock_manager.api.meal_schemas import MealSlot, MealStatus


class CalendarCook(BaseModel):
    kind: Literal["cooked"] = "cooked"
    recipe_id: int
    title: str
    meal_id: int | None


class CalendarMealEntry(BaseModel):
    recipe_id: int | None
    title: str


class CalendarMeal(BaseModel):
    kind: Literal["meal"] = "meal"
    meal_id: int
    slot: MealSlot
    status: MealStatus
    entries: list[CalendarMealEntry] = Field(default_factory=list)


class CalendarDining(BaseModel):
    kind: Literal["dining"] = "dining"
    note_id: int
    title: str
    place: str | None
    rating: int | None


class CalendarItem(BaseModel):
    id: int
    name: str
    label: str | None


InventoryKind = Literal["purchased", "needed_now", "expiring"]


class CalendarInventory(BaseModel):
    kind: InventoryKind
    count: int = 0
    items: list[CalendarItem] = Field(default_factory=list)


CalendarEvent = Annotated[
    CalendarMeal | CalendarCook | CalendarDining | CalendarInventory, Field(discriminator="kind"),
]


class CalendarSummary(BaseModel):
    cooked: int = 0
    purchased: int = 0
    expiring: int = 0
    meals_planned: int = 0
    dining: int = 0


class CalendarDay(BaseModel):
    date: date
    events: list[CalendarEvent] = Field(default_factory=list)
    summary: CalendarSummary = Field(default_factory=CalendarSummary)


class CalendarTopRecipe(BaseModel):
    recipe_id: int
    title: str
    count: int


class CalendarResponse(BaseModel):
    days: list[CalendarDay]
    totals: CalendarSummary
    top_recipes: list[CalendarTopRecipe]

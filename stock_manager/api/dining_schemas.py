"""Dining note input and response models."""

from datetime import date, datetime
from typing import Annotated, Literal

from pydantic import BaseModel, ConfigDict, Field, StringConstraints, field_validator

from stock_manager.api.recipe_schemas import ExpandResponse
from stock_manager.api.schemas import DateStr

Title = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=100)]


class DiningNoteUpdate(BaseModel):
    title: Title | None = None
    place: str | None = Field(None, max_length=100)
    eaten_on: DateStr | None = None
    taste_notes: str | None = Field(None, max_length=2000)
    rating: int | None = Field(None, ge=1, le=5, strict=True)
    recipe_id: int | None = Field(None, gt=0, le=2**63 - 1, strict=True)

    @field_validator("title", "eaten_on", mode="before")
    @classmethod
    def reject_null(cls, value):
        if value is None:
            raise ValueError("Omit this field to leave it unchanged")
        return value


class DiningNoteCreate(DiningNoteUpdate):
    title: Title


class DiningNoteResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: int
    title: str
    place: str | None
    eaten_on: date
    taste_notes: str | None
    rating: int | None
    recipe_id: int | None
    member_id: int | None
    created_at: datetime
    updated_at: datetime
    photo_count: int = 0
    photo_ids: list[int] = Field(default_factory=list)


class DiningPhotoResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: int
    note_id: int
    sha256: str
    position: int
    created_at: datetime


class GuessRequest(BaseModel):
    locale: str | None = Field(None, max_length=35)


class GuessResponse(ExpandResponse):
    guess: Literal[True] = True
    guess_notes: str = Field(min_length=1, max_length=300)

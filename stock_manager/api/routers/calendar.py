"""Read the household calendar for an inclusive date range."""

from datetime import date
from typing import Annotated

from fastapi import APIRouter, Depends, Query
from sqlalchemy.orm import Session

from stock_manager.api.calendar_schemas import CalendarResponse
from stock_manager.api.calendar_services import read_calendar
from stock_manager.api.db import get_session
from stock_manager.api.schemas import DateStr

router = APIRouter()


@router.get("", response_model=CalendarResponse)
def get_calendar(
    db: Annotated[Session, Depends(get_session)],
    start: Annotated[DateStr, Query(alias="from")],
    end: Annotated[DateStr, Query(alias="to")],
):
    return read_calendar(db, date.fromisoformat(start), date.fromisoformat(end))

"""Batch reads for household dates and calendar events."""

from collections import Counter
from collections.abc import Iterable
from datetime import date, datetime, timedelta

from sqlalchemy import case, func, select
from sqlalchemy.orm import Session

from stock_manager.api import localization
from stock_manager.api.calendar_schemas import (
    CalendarCook,
    CalendarDay,
    CalendarDining,
    CalendarInventory,
    CalendarItem,
    CalendarMeal,
    CalendarMealEntry,
    CalendarResponse,
    CalendarSummary,
    CalendarTopRecipe,
    InventoryKind,
)
from stock_manager.api.errors import APIError
from stock_manager.api.meal_schemas import MEAL_SLOTS
from stock_manager.api.models import DiningNote, Item, Meal, MealEntry, Recipe, RecipeUsageHistory, RestockItem

MAX_DAYS = 62


def last_cooked_dates(db: Session, recipe_ids: Iterable[int | None]) -> dict[int, date]:
    ids = {recipe_id for recipe_id in recipe_ids if recipe_id is not None}
    if not ids:
        return {}
    history = RecipeUsageHistory
    rows = db.execute(
        select(history.recipe_id, func.max(history.created_at))
        .where(history.event_type == "cooked", history.recipe_id.in_(ids))
        .group_by(history.recipe_id)
    ).all()
    if not rows:
        return {}
    zone = localization.household_timezone(db)
    return {recipe_id: localization.household_date(db, stamp, zone=zone) for recipe_id, stamp in rows}


def _range_error() -> APIError:
    return APIError(422, "calendar_range_invalid", "Calendar range must cover 1–62 days", max_days=MAX_DAYS)


def _add_meals(db: Session, days: dict[date, CalendarDay], start: date, end: date) -> None:
    slot_order = case({slot: index for index, slot in enumerate(MEAL_SLOTS)}, value=Meal.slot)
    rows = db.execute(
        select(Meal.date, Meal.id, Meal.slot, Meal.status, MealEntry.id,
               MealEntry.recipe_id, func.coalesce(Recipe.title, MealEntry.text))
        .select_from(Meal)
        .outerjoin(MealEntry, MealEntry.meal_id == Meal.id)
        .outerjoin(Recipe, Recipe.id == MealEntry.recipe_id)
        .where(Meal.date.between(start, end))
        .order_by(Meal.date, slot_order, Meal.id, MealEntry.position, MealEntry.id)
    )
    meals = {}
    for day, meal_id, slot, status, entry_id, recipe_id, title in rows:
        meal = meals.get(meal_id)
        if meal is None:
            meal = meals[meal_id] = CalendarMeal(meal_id=meal_id, slot=slot, status=status)
            days[day].events.append(meal)
            days[day].summary.meals_planned += status == "planned"
        if entry_id is not None:
            meal.entries.append(CalendarMealEntry(recipe_id=recipe_id, title=title))


def _add_inventory(
    days: dict[date, CalendarDay], kind: InventoryKind, rows: Iterable[tuple[date, int, str, str | None]],
) -> None:
    events = {}
    for day, item_id, name, label in rows:
        event = events.get(day)
        if event is None:
            event = events[day] = CalendarInventory(kind=kind)
            days[day].events.append(event)
        event.count += 1
        if len(event.items) < 5:
            event.items.append(CalendarItem(id=item_id, name=name, label=label))
    for day, event in events.items():
        if kind == "purchased":
            days[day].summary.purchased = event.count
        elif kind == "expiring":
            days[day].summary.expiring = event.count


def read_calendar(db: Session, start: date, end: date) -> CalendarResponse:
    span = (end - start).days + 1
    if not 1 <= span <= MAX_DAYS:
        raise _range_error()
    zone = localization.household_timezone(db)
    try:
        lower, _ = localization.household_day_utc_bounds(db, start, zone=zone)
        _, upper = localization.household_day_utc_bounds(db, end, zone=zone)
    except OverflowError:
        raise _range_error() from None
    # At the maximum representable UTC timestamp there is no following instant.
    last_stamp = upper if upper == datetime.max else upper - datetime.resolution

    days = {day: CalendarDay(date=day) for day in (start + timedelta(days=i) for i in range(span))}
    _add_meals(db, days, start, end)

    history = RecipeUsageHistory
    cooks = db.execute(
        select(history.created_at, history.recipe_id, Recipe.title, history.meal_id)
        .join(Recipe, Recipe.id == history.recipe_id)
        .where(history.event_type == "cooked", history.created_at.between(lower, last_stamp))
        .order_by(history.created_at, history.id)
    )
    counts: Counter[tuple[int, str]] = Counter()
    for stamp, recipe_id, title, meal_id in cooks:
        day = days[localization.household_date(db, stamp, zone=zone)]
        day.events.append(CalendarCook(recipe_id=recipe_id, title=title, meal_id=meal_id))
        day.summary.cooked += 1
        counts[recipe_id, title] += 1

    dining = db.execute(
        select(DiningNote.eaten_on, DiningNote.id, DiningNote.title, DiningNote.place, DiningNote.rating)
        .where(DiningNote.eaten_on.between(start, end))
        .order_by(DiningNote.eaten_on, DiningNote.id)
    )
    for day, note_id, title, place, rating in dining:
        days[day].events.append(CalendarDining(note_id=note_id, title=title, place=place, rating=rating))
        days[day].summary.dining += 1

    first, last = start.isoformat(), end.isoformat()
    purchases = db.execute(
        select(Item.purchase_date, Item.id, Item.name, Item.label)
        .where(Item.purchase_date.between(first, last))
        .order_by(Item.id)
    )
    _add_inventory(days, "purchased", (
        (date.fromisoformat(day), item_id, name, label) for day, item_id, name, label in purchases
    ))

    restocks = db.execute(
        select(RestockItem.needed_now_at, RestockItem.id, RestockItem.name, RestockItem.label)
        .where(RestockItem.status == "pending", RestockItem.needed_now_at.between(lower, last_stamp))
        .order_by(RestockItem.id)
    )
    _add_inventory(days, "needed_now", (
        (localization.household_date(db, stamp, zone=zone), item_id, name, label)
        for stamp, item_id, name, label in restocks
    ))

    expiration = Item.current_expiration_date
    expirations = db.execute(
        select(expiration, Item.id, Item.name, Item.label)
        .where(Item.status != "consumed", expiration != "infinite", expiration.between(first, last))
        .order_by(Item.id)
    )
    _add_inventory(days, "expiring", (
        (date.fromisoformat(day), item_id, name, label) for day, item_id, name, label in expirations
    ))

    totals = CalendarSummary(**{
        field: sum(getattr(day.summary, field) for day in days.values()) for field in CalendarSummary.model_fields
    })
    top_recipes = [
        CalendarTopRecipe(recipe_id=recipe_id, title=title, count=count)
        for (recipe_id, title), count in sorted(counts.items(), key=lambda row: (-row[1], row[0][0]))[:5]
    ]
    return CalendarResponse(days=list(days.values()), totals=totals, top_recipes=top_recipes)

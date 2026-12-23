"""做饭时「正在用」的库存提示（#282）。

只有这里会写 stock_holds。以后要推送给家人时，从 replace_holds、release_cook 和 release_dish 接出去即可。
"""

from datetime import timedelta
from decimal import Decimal

from sqlalchemy import delete, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from stock_manager.api.errors import APIError
from stock_manager.api.meal_services import get_meal
from stock_manager.api.models import Item, Recipe, StockHold, utcnow
from stock_manager.api.space_scope import current_space
from stock_manager.api.stock_hold_schemas import StockHoldUpdate

# 没人收尾时自动消失。每次提交都重新计时。
HOLD_LIFETIME = timedelta(hours=6)


def prune_holds(db: Session, now) -> None:
    db.execute(delete(StockHold).where(StockHold.expires_at <= now))


def _delete(db: Session, ids: list[int]) -> None:
    # 先读出主键再删，避免 MySQL 按范围加锁后互相等待。
    if ids:
        db.execute(delete(StockHold).where(
            StockHold.space_id == current_space(db), StockHold.id.in_(ids),
        ).execution_options(synchronize_session="fetch"))


def replace_holds(db: Session, cook_id: str, data: StockHoldUpdate, member_id: int | None) -> list[StockHold]:
    """把这次做饭的「正在用」换成提交的内容。重复提交同样的内容结果不变。"""
    if data.meal_id is not None:
        get_meal(db, data.meal_id)
    recipe_ids = {line.recipe_id for line in data.lines if line.recipe_id is not None}
    if recipe_ids - set(db.scalars(select(Recipe.id).where(Recipe.id.in_(recipe_ids)))):
        raise APIError(404, "recipe_not_found", "Recipe not found")

    # 提示不能挡住做饭：刚被删掉或移走的库存直接略过。
    items = {item.id: item for item in db.scalars(select(Item).where(
        Item.id.in_({line.item_id for line in data.lines}), Item.status != "moved",
    ))}
    existing = {(hold.dish_index, hold.item_id): hold for hold in db.scalars(
        select(StockHold).where(StockHold.cook_id == cook_id),
    )}
    expires_at = utcnow() + HOLD_LIFETIME
    # 做饭人不因为家人代为修改而变。
    member_id = next((hold.member_id for hold in existing.values()), member_id)
    try:
        # 按库存 id 写入，和扣库存时加锁的顺序一致。
        for line in sorted(data.lines, key=lambda line: (line.item_id, line.dish_index)):
            item = items.get(line.item_id)
            if item is None:
                continue
            hold = existing.pop((line.dish_index, line.item_id), None)
            if hold is None:
                hold = StockHold(cook_id=cook_id, dish_index=line.dish_index, item_id=item.id, member_id=member_id)
                db.add(hold)
            hold.recipe_id = line.recipe_id
            hold.meal_id = data.meal_id
            hold.quantity = line.quantity
            hold.quantity_unit = item.quantity_unit
            hold.expires_at = expires_at
        db.flush()
        _delete(db, [hold.id for hold in existing.values()])
        db.commit()
    except IntegrityError:
        db.rollback()
        raise APIError(409, "stock_hold_conflict", "This cook was changed at the same time, try again") from None
    return list(db.scalars(select(StockHold).where(StockHold.cook_id == cook_id).order_by(
        StockHold.dish_index, StockHold.item_id,
    )))


def release_cook(db: Session, cook_id: str) -> None:
    """放弃或做完：去掉这次做饭的全部提示。已经没有时也算成功。"""
    _delete(db, list(db.scalars(select(StockHold.id).where(StockHold.cook_id == cook_id))))
    db.commit()


def release_dish(db: Session, cook_id: str, recipe_id: int, dish_index: int | None) -> None:
    """在扣库存的事务里去掉这道菜的提示，由调用方提交。"""
    query = select(StockHold.id).where(StockHold.cook_id == cook_id)
    if dish_index is None:
        query = query.where(StockHold.recipe_id == recipe_id)
    else:
        query = query.where(StockHold.dish_index == dish_index)
    _delete(db, list(db.scalars(query)))


def held_by_others(db: Session, items: list[Item], cook_id: str | None) -> dict[int, Decimal]:
    """每份库存被别的做饭占用多少，不超过现有数量。"""
    stock = {item.id: item for item in items}
    totals: dict[int, Decimal] = {}
    for hold in db.scalars(select(StockHold).where(StockHold.expires_at > utcnow())):
        item = stock.get(hold.item_id)
        if item is None or hold.cook_id == cook_id or hold.quantity_unit != item.quantity_unit:
            continue
        totals[item.id] = min(item.quantity_value, totals.get(item.id, Decimal(0)) + hold.quantity)
    return totals

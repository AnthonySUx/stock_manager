"""「正在用」的请求和响应（#282）。"""

from datetime import datetime

from pydantic import BaseModel, Field, model_validator

from stock_manager.api.schemas import SQL_INTEGER_MAX, PositiveStockQuantity


class StockHoldLine(BaseModel):
    # 这次做饭里的第几道，从 0 开始。同一道菜出现两次时用不同的序号。
    dish_index: int = Field(ge=0, le=99)
    recipe_id: int | None = Field(default=None, gt=0, le=SQL_INTEGER_MAX)
    item_id: int = Field(gt=0, le=SQL_INTEGER_MAX)
    quantity: PositiveStockQuantity


class StockHoldUpdate(BaseModel):
    meal_id: int | None = Field(default=None, gt=0, le=SQL_INTEGER_MAX)
    # 还没做好的菜的全部用量。不在里面的会被去掉。
    lines: list[StockHoldLine] = Field(max_length=200)

    @model_validator(mode="after")
    def lines_are_unique(self):
        keys = {(line.dish_index, line.item_id) for line in self.lines}
        if len(keys) != len(self.lines):
            raise ValueError("Each stock item can appear once per dish")
        return self


class StockHoldResponse(BaseModel):
    dish_index: int
    recipe_id: int | None
    item_id: int
    quantity: float
    quantity_unit: str

    model_config = {"from_attributes": True}


class StockHoldsResponse(BaseModel):
    cook_id: str
    # 全部略过时没有过期时间。
    expires_at: datetime | None
    lines: list[StockHoldResponse]

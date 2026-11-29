"""Read and count persistent shopping note photos by exact product key."""

from sqlalchemy import func, select
from sqlalchemy.orm import Session

from stock_manager.api import media
from stock_manager.api.models import ProductNotePhoto, RestockItem


def product_key(name: str) -> str:
    """Remove whitespace and lower-case the actual product name."""
    return "".join(name.split()).lower()


def restock_product_keys(item: RestockItem) -> tuple[str, ...]:
    key = product_key(item.name)
    if item.source_item is not None:
        source_key = product_key(item.source_item.name)
        if source_key != key:
            return key, source_key
    return (key,)


def product_photos(db: Session, key: str, *, for_update: bool = False) -> list[ProductNotePhoto]:
    statement = select(ProductNotePhoto).where(ProductNotePhoto.product_key == key).order_by(
        ProductNotePhoto.position, ProductNotePhoto.id,
    )
    if for_update:
        statement = statement.with_for_update().execution_options(populate_existing=True)
    return list(db.scalars(statement))


def restock_note_photo_counts(db: Session, items: list[RestockItem]) -> dict[int, int]:
    if not items or not media.available():
        return {}
    keys_by_item = {item.id: restock_product_keys(item) for item in items}
    keys = {key for product_keys in keys_by_item.values() for key in product_keys}
    counts = dict(db.execute(
        select(ProductNotePhoto.product_key, func.count())
        .where(ProductNotePhoto.product_key.in_(keys))
        .group_by(ProductNotePhoto.product_key),
    ).all())
    return {
        item_id: sum(counts.get(key, 0) for key in product_keys)
        for item_id, product_keys in keys_by_item.items()
    }

"""Authenticated shopping note photo endpoints."""

from datetime import datetime
from typing import Annotated, Literal

from fastapi import APIRouter, Depends, Header, Response
from pydantic import BaseModel, Field, computed_field
from sqlalchemy import func, select
from sqlalchemy.orm import Session

from stock_manager.api import activity
from stock_manager.api import media, note_photos
from stock_manager.api.db import get_session
from stock_manager.api.errors import APIError
from stock_manager.api.members import ActivityActor
from stock_manager.api.models import ProductNotePhoto, RestockItem
from stock_manager.api.uploads import read_note_photo_file

router = APIRouter(tags=["Note Photos"], dependencies=[Depends(media.require_media)])
DBSession = Annotated[Session, Depends(get_session)]
PHOTO_LIMIT = 3


class NotePhotoResponse(BaseModel):
    id: int
    product_key: str
    display_name: str
    sha256: str
    width: int
    height: int
    byte_size: int
    position: int
    created_by_member_id: int | None
    created_at: datetime
    via_source_item: bool = False

    model_config = {"from_attributes": True}

    @computed_field
    @property
    def image_url(self) -> str:
        return f"/api/note-photos/{self.id}/image"

    @computed_field
    @property
    def thumb_url(self) -> str:
        return f"{self.image_url}?size=thumb"


class NotePhotoProduct(BaseModel):
    product_key: str
    display_name: str
    count: int


class NotePhotoUpdate(BaseModel):
    position: int = Field(ge=0)


def _restock(db: Session, item_id: int, *, lock: bool = False) -> RestockItem:
    statement = select(RestockItem).where(RestockItem.id == item_id)
    item = db.scalar(statement.with_for_update() if lock else statement)
    if item is None:
        raise APIError(404, "restock_not_found", "Restock item not found")
    return item


def _photo(db: Session, photo_id: int) -> ProductNotePhoto:
    photo = db.get(ProductNotePhoto, photo_id)
    if photo is None:
        raise APIError(404, "photo_not_found", "Note photo not found")
    return photo


@router.get("/restock/{item_id}/photos", response_model=list[NotePhotoResponse])
def list_restock_photos(item_id: int, db: DBSession):
    item = _restock(db, item_id)
    return [
        NotePhotoResponse.model_validate(photo).model_copy(update={"via_source_item": index > 0})
        for index, key in enumerate(note_photos.restock_product_keys(item))
        for photo in note_photos.product_photos(db, key)
    ]


@router.post(
    "/restock/{item_id}/photos", response_model=NotePhotoResponse, status_code=201,
    openapi_extra={"requestBody": {"required": True, "content": {"multipart/form-data": {"schema": {
        "type": "object", "required": ["file"], "properties": {"file": {"type": "string", "format": "binary"}},
    }}}}},
)
@media.file_transaction()
@activity.audited()
def add_restock_photo(
    item_id: int, db: DBSession,
    data: Annotated[bytes, Depends(read_note_photo_file)],
    actor: ActivityActor,
):
    item = _restock(db, item_id, lock=True)
    if item.status == "done":
        raise APIError(409, "restock_already_done", "Restock item is already done")
    key = note_photos.product_key(item.name)
    photos = note_photos.product_photos(db, key)
    if len(photos) >= PHOTO_LIMIT:
        raise APIError(
            422, "photo_limit_reached", "Product note photo limit reached",
            group="restock_note", limit=PHOTO_LIMIT,
        )

    stored = media.store_image(data)
    try:
        photo = ProductNotePhoto(
            product_key=key,
            display_name=photos[0].display_name if photos else item.name,
            position=photos[-1].position + 1 if photos else 0,
            created_by_member_id=activity.actor_member_id(actor.member),
            sha256=stored.sha256, width=stored.width, height=stored.height, byte_size=stored.bytes,
        )
        db.add(photo)
        db.commit()
    except Exception:
        db.rollback()
        media.delete_files_if_unused(db, stored.sha256)
        raise
    return photo


@router.patch("/note-photos/{photo_id}", response_model=NotePhotoResponse)
@media.file_transaction()
@activity.audited()
def reorder_photo(actor: ActivityActor, photo_id: int, data: NotePhotoUpdate, db: DBSession):
    photo = _photo(db, photo_id)
    photo.position = data.position
    db.commit()
    return photo


@router.delete("/note-photos/{photo_id}", status_code=204)
@media.file_transaction()
@activity.audited()
def delete_photo(actor: ActivityActor, photo_id: int, db: DBSession) -> Response:
    photo = _photo(db, photo_id)
    sha256 = photo.sha256
    db.delete(photo)
    db.commit()
    media.delete_files_if_unused(db, sha256)
    return Response(status_code=204)


@router.get("/note-photos/products", response_model=list[NotePhotoProduct])
def list_products(db: DBSession):
    photos = ProductNotePhoto
    rows = db.execute(
        select(photos.product_key, func.min(photos.display_name), func.count())
        .group_by(photos.product_key).order_by(photos.product_key),
    )
    return [NotePhotoProduct(product_key=key, display_name=name, count=count) for key, name, count in rows]


@router.get("/note-photos/products/{product_key:path}", response_model=list[NotePhotoResponse])
def list_product_photos(product_key: str, db: DBSession):
    return note_photos.product_photos(db, product_key)


@router.get("/note-photos/{photo_id}/image")
def get_image(
    photo_id: int, db: DBSession, size: Literal["full", "thumb"] = "full",
    if_none_match: Annotated[str | None, Header()] = None,
):
    photo = _photo(db, photo_id)
    return media.image_response(photo.sha256, size, if_none_match, not_found_detail="Note photo not found")

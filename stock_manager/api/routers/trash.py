"""List and restore recently deleted records in the current space."""

from typing import Annotated

from fastapi import APIRouter, Depends
from sqlalchemy.orm import Session

from stock_manager.api import trash_services
from stock_manager.api.db import get_session
from stock_manager.api.members import ActivityActor
from stock_manager.api.schemas import MessageResponse

router = APIRouter()
DBSession = Annotated[Session, Depends(get_session)]


@router.get("", response_model=list[trash_services.TrashEntry])
def list_trash(db: DBSession):
    return trash_services.list_deleted(db)


@router.post("/{kind}/{record_id}/restore", response_model=MessageResponse)
def restore_trash(kind: str, record_id: int, db: DBSession, actor: ActivityActor):
    trash_services.restore(db, kind, record_id, member=actor.member, operation_id=actor.operation_id)
    return {"message": "Record restored"}

"""Dining notes, their photo files, and background recipe guesses."""

from datetime import date
from typing import Annotated, Literal

from fastapi import APIRouter, Depends, Header, Path, Query, Request, Response
from sqlalchemy.orm import Session
from starlette.concurrency import run_in_threadpool

from stock_manager.api import dining_services, media
from stock_manager.api.ai_job_schemas import JobAccepted
from stock_manager.api.auth import AuthContext, require_auth
from stock_manager.api.db import get_session
from stock_manager.api.dining_schemas import DiningNoteCreate, DiningNoteResponse, DiningNoteUpdate, DiningPhotoResponse, GuessRequest
from stock_manager.api.members import ActivityActor
from stock_manager.api.routers.ai_jobs import JobRunner
from stock_manager.api.schemas import DateStr
from stock_manager.api.uploads import read_note_photo_file

router = APIRouter()
DBSession = Annotated[Session, Depends(get_session)]
ResourceID = Annotated[int, Path(gt=0, le=2**63 - 1)]


@router.get("", response_model=list[DiningNoteResponse])
def list_notes(db: DBSession, start: Annotated[DateStr | None, Query(alias="from")] = None,
               end: Annotated[DateStr | None, Query(alias="to")] = None,
               q: Annotated[str | None, Query(max_length=100)] = None):
    return dining_services.list_notes(
        db, start=date.fromisoformat(start) if start else None, end=date.fromisoformat(end) if end else None,
        keyword=q,
    )


@router.post("", response_model=DiningNoteResponse, status_code=201)
def create_note(data: DiningNoteCreate, db: DBSession, actor: ActivityActor):
    return dining_services.create_note(db, data, member=actor.member, operation_id=actor.operation_id)


@router.get("/{note_id}", response_model=DiningNoteResponse)
def get_note(note_id: ResourceID, db: DBSession):
    return dining_services.note_response(db, note_id)


@router.patch("/{note_id}", response_model=DiningNoteResponse)
def update_note(note_id: ResourceID, data: DiningNoteUpdate, db: DBSession, actor: ActivityActor):
    return dining_services.update_note(db, note_id, data, member=actor.member, operation_id=actor.operation_id)


@router.delete("/{note_id}", status_code=204)
def delete_note(note_id: ResourceID, db: DBSession, actor: ActivityActor):
    dining_services.delete_note(db, note_id, member=actor.member, operation_id=actor.operation_id)
    return Response(status_code=204)


@router.post(
    "/{note_id}/photos", response_model=DiningPhotoResponse, status_code=201,
    openapi_extra={"requestBody": {"required": True, "content": {"multipart/form-data": {"schema": {
        "type": "object", "required": ["file"], "properties": {"file": {"type": "string", "format": "binary"}},
    }}}}},
)
def create_photo(note_id: ResourceID, data: Annotated[bytes, Depends(read_note_photo_file)],
                 db: DBSession, actor: ActivityActor):
    return dining_services.add_photo(db, note_id, data, member=actor.member, operation_id=actor.operation_id)


@router.get("/{note_id}/photos/{photo_id}/image")
def photo_image(note_id: ResourceID, photo_id: ResourceID, db: DBSession, size: Literal["full", "thumb"] = "full",
                if_none_match: Annotated[str | None, Header()] = None):
    photo = dining_services.get_photo(db, note_id, photo_id)
    return media.image_response(photo.sha256, size, if_none_match, not_found_detail="Dining photo not found")


@router.delete("/{note_id}/photos/{photo_id}", status_code=204)
def delete_photo(note_id: ResourceID, photo_id: ResourceID, db: DBSession, actor: ActivityActor):
    dining_services.delete_photo(db, note_id, photo_id, member=actor.member, operation_id=actor.operation_id)
    return Response(status_code=204)


@router.post("/{note_id}/guess-recipe", response_model=JobAccepted, status_code=202)
async def submit_guess(note_id: ResourceID, request: Request, db: DBSession, actor: ActivityActor,
                       runner: JobRunner, auth: Annotated[AuthContext, Depends(require_auth)],
                       data: GuessRequest | None = None, accept_language: Annotated[str | None, Header()] = None):
    job_id = await run_in_threadpool(
        dining_services.submit_guess, db, note_id, data.locale if data is not None else None, accept_language,
        limiter=request.app.state.ai_rate_limiter, token=auth.legacy_token, member=actor.member, operation_id=actor.operation_id,
    )
    runner.schedule(job_id)
    return JobAccepted(job_id=job_id)

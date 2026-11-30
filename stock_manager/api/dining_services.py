"""Dining note persistence, media references, and guess submissions."""

from collections import defaultdict
from datetime import date

from sqlalchemy import delete, or_, select
from sqlalchemy.orm import Session

from stock_manager.api import activity, ai_client, localization, media
from stock_manager.api.ai_job_services import submit_job
from stock_manager.api.dining_schemas import DiningNoteCreate, DiningNoteResponse, DiningNoteUpdate, DiningPhotoResponse
from stock_manager.api.errors import APIError
from stock_manager.api.space_scope import current_space
from stock_manager.api.models import AIJob, DiningNote, DiningNotePhoto, Recipe
from stock_manager.api.text_search import contains_ci

PHOTO_LIMIT = 6


def dining_note_not_found() -> APIError:
    return APIError(404, "dining_note_not_found", "Dining note not found")


def dining_note_empty() -> APIError:
    return APIError(422, "dining_note_empty", "Add a dining photo or taste notes first")


def get_note(db: Session, note_id: int, *, lock: bool = False) -> DiningNote:
    statement = select(DiningNote).where(DiningNote.id == note_id)
    note = db.scalar(statement.with_for_update() if lock else statement)
    if note is None:
        raise dining_note_not_found()
    return note


def _responses(db: Session, notes: list[DiningNote]) -> list[DiningNoteResponse]:
    if not notes:
        return []
    photo_ids = defaultdict(list)
    for note_id, photo_id in db.execute(
        select(DiningNotePhoto.note_id, DiningNotePhoto.id)
        .where(DiningNotePhoto.note_id.in_([note.id for note in notes]))
        .order_by(DiningNotePhoto.position, DiningNotePhoto.id)
    ):
        photo_ids[note_id].append(photo_id)
    return [
        DiningNoteResponse.model_validate(note).model_copy(update={
            "photo_count": len(photo_ids[note.id]), "photo_ids": photo_ids[note.id],
        })
        for note in notes
    ]


def list_notes(db: Session, *, start: date | None, end: date | None, keyword: str | None) -> list[DiningNoteResponse]:
    if start and end and start > end:
        raise APIError(422, "validation_error", "from must not follow to")
    statement = select(DiningNote).order_by(DiningNote.eaten_on.desc(), DiningNote.id.desc())
    if start:
        statement = statement.where(DiningNote.eaten_on >= start)
    if end:
        statement = statement.where(DiningNote.eaten_on <= end)
    if keyword:
        statement = statement.where(or_(contains_ci(DiningNote.title, keyword), contains_ci(DiningNote.place, keyword)))
    return _responses(db, list(db.scalars(statement)))


def note_response(db: Session, note_id: int) -> DiningNoteResponse:
    return _responses(db, [get_note(db, note_id)])[0]


def _note_fields(db: Session, data: DiningNoteCreate | DiningNoteUpdate) -> dict:
    fields = data.model_dump(exclude_unset=True)
    if "eaten_on" in fields:
        fields["eaten_on"] = date.fromisoformat(fields["eaten_on"])
    recipe_id = fields.get("recipe_id")
    if recipe_id is not None and db.scalar(select(Recipe).where(Recipe.id == recipe_id)) is None:
        raise APIError(404, "recipe_not_found", "Recipe not found")
    return fields


@activity.audited()
def create_note(db: Session, data: DiningNoteCreate, *, member=None, operation_id=None) -> DiningNoteResponse:
    fields = _note_fields(db, data)
    if "eaten_on" not in fields:
        fields["eaten_on"] = localization.today(db)
    note = DiningNote(**fields, member_id=activity.actor_member_id(member))
    db.add(note)
    db.commit()
    return DiningNoteResponse.model_validate(note)


@activity.audited()
def update_note(db: Session, note_id: int, data: DiningNoteUpdate, *, member=None,
                operation_id=None) -> DiningNoteResponse:
    note = get_note(db, note_id, lock=True)
    for field, value in _note_fields(db, data).items():
        setattr(note, field, value)
    db.commit()
    return _responses(db, [note])[0]


def _lock_photos(db: Session, note_id: int) -> list[DiningNotePhoto]:
    return list(db.scalars(
        select(DiningNotePhoto).where(DiningNotePhoto.note_id == note_id)
        .order_by(DiningNotePhoto.position, DiningNotePhoto.id).with_for_update()
    ))


def _invalidate_guesses(db: Session, note_id: int) -> None:
    # Keep a durable marker without copying photo IDs or text into the job request.
    # The runner turns it into a failure when it takes the job from the queue.
    statement = select(AIJob).where(
        AIJob.kind == "recipe_guess", AIJob.status == "queued", AIJob.request["note_id"].as_integer() == note_id,
    ).with_for_update()
    for job in db.scalars(statement):
        job.error_code = "dining_note_not_found"


@media.file_transaction()
@activity.audited()
def delete_note(db: Session, note_id: int, *, member=None, operation_id=None) -> None:
    note = get_note(db, note_id, lock=True)
    photos = _lock_photos(db, note_id)
    hashes = {photo.sha256 for photo in photos}
    activity.note_deleted(db, photos)
    _invalidate_guesses(db, note_id)
    db.execute(delete(DiningNotePhoto).where(DiningNotePhoto.note_id.in_(select(DiningNote.id).where(
        DiningNote.id == note_id, DiningNote.space_id == current_space(db),
    ))))
    db.delete(note)
    db.commit()
    for digest in hashes:
        media.delete_files_if_unused(db, digest)


def get_photo(db: Session, note_id: int, photo_id: int) -> DiningNotePhoto:
    photo = db.scalar(select(DiningNotePhoto).where(DiningNotePhoto.note_id == note_id, DiningNotePhoto.id == photo_id))
    if photo is None:
        raise APIError(404, "photo_not_found", "Dining photo not found")
    return photo


@media.file_transaction(rollback_files=True)
@activity.audited()
def add_photo(db: Session, note_id: int, data: bytes, *, member=None, operation_id=None) -> DiningPhotoResponse:
    get_note(db, note_id, lock=True)
    photos = _lock_photos(db, note_id)
    if len(photos) >= PHOTO_LIMIT:
        raise APIError(422, "photo_limit_reached", "Too many photos", group="dining_note", limit=PHOTO_LIMIT)
    stored = media.store_image(data)
    photo = DiningNotePhoto(note_id=note_id, sha256=stored.sha256,
                            position=photos[-1].position + 1 if photos else 0)
    db.add(photo)
    db.flush()
    result = DiningPhotoResponse.model_validate(photo)
    db.commit()
    return result


@media.file_transaction()
@activity.audited()
def delete_photo(db: Session, note_id: int, photo_id: int, *, member=None, operation_id=None) -> None:
    get_note(db, note_id, lock=True)
    photo = db.scalar(select(DiningNotePhoto).where(
        DiningNotePhoto.note_id == note_id, DiningNotePhoto.id == photo_id,
    ).with_for_update())
    if photo is None:
        raise APIError(404, "photo_not_found", "Dining photo not found")
    digest = photo.sha256
    db.delete(photo)
    db.commit()
    media.delete_files_if_unused(db, digest)


def submit_guess(db: Session, note_id: int, language: str | None, accept_language: str | None, *,
                 limiter, token: str | None, member=None, operation_id=None) -> str:
    note = get_note(db, note_id, lock=True)
    if not (note.taste_notes or "").strip() and not _lock_photos(db, note_id):
        raise dining_note_empty()
    if not ai_client.get_config().available:
        raise ai_client.AIUnavailableError("AI is not configured")
    locale, _ = localization.resolve_locale(language, accept_language, localization.household_locale(db))
    with limiter.accept(token):
        return submit_job(db, "recipe_guess", {"note_id": note_id, "locale": locale},
                          member=member, operation_id=operation_id)

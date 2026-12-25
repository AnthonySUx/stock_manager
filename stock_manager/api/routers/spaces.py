"""Session-only space and membership endpoints."""

from hmac import compare_digest
from typing import Annotated, Literal

from fastapi import APIRouter, Depends, Path, Request
from pydantic import BaseModel, BeforeValidator, StringConstraints
from sqlalchemy import func, select
from sqlalchemy.orm import Session

from stock_manager.api import account_services, media, space_services
from stock_manager.api.auth import AuthContext, configured_token, legacy_enabled, require_auth
from stock_manager.api.db import get_session
from stock_manager.api.errors import APIError
from stock_manager.api.space_scope import legacy_id
from stock_manager.api.models import HouseholdMember, Space
from stock_manager.api.schemas import SQL_INTEGER_MAX

router = APIRouter()

DB = Annotated[Session, Depends(get_session)]
CurrentAuth = Annotated[AuthContext, Depends(require_auth)]


class SpaceInput(BaseModel):
    name: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=100)]


class JoinInput(BaseModel):
    code: str


class RemoveInput(BaseModel):
    auth_key: str


class SpaceResponse(BaseModel):
    id: int
    kind: Literal["personal", "shared"]
    name: str
    member_id: int
    member_count: int
    can_remove: bool


class InviteResponse(BaseModel):
    code: str


class SpaceMemberResponse(BaseModel):
    account_id: int
    name: str
    color: str


def _member_list_space_id(value: str) -> int:
    digits = value.lstrip("0")
    if not digits.isascii() or not digits.isdecimal() or len(digits) > 10:
        raise space_services.space_not_found()
    space_id = int(digits)
    if space_id > SQL_INTEGER_MAX:
        raise space_services.space_not_found()
    return space_id


def _response(space: Space, account_id: int, member_id: int, member_count: int) -> SpaceResponse:
    return SpaceResponse(
        id=space.id, kind=space.kind, name=space.name, member_id=member_id, member_count=member_count,
        can_remove=space.remover_account_id == account_id,
    )


def _member_count(db: Session, space_id: int) -> int:
    return db.scalar(select(func.count()).select_from(space_services.active_members(space_id).subquery()))


@router.get("", response_model=list[SpaceResponse])
def list_spaces(auth: CurrentAuth, db: DB):
    members = HouseholdMember
    counts = select(members.space_id, func.count().label("member_count")).where(
        members.account_id.is_not(None), members.archived_at.is_(None),
    ).group_by(members.space_id).subquery()
    rows = db.execute(select(Space, members.id, counts.c.member_count).join(
        members, members.space_id == Space.id,
    ).join(counts, counts.c.space_id == Space.id).where(
        members.account_id == auth.account.id, members.archived_at.is_(None),
    ).order_by(Space.id))
    return [_response(space, auth.account.id, member_id, count) for space, member_id, count in rows]


@router.get("/{space_id}/members", response_model=list[SpaceMemberResponse])
def list_space_members(
    space_id: Annotated[int, BeforeValidator(_member_list_space_id), Path(ge=1, le=SQL_INTEGER_MAX)],
    auth: CurrentAuth,
    db: DB,
):
    member = HouseholdMember
    active = space_services.active_members(space_id)
    can_read = active.where(member.account_id == auth.account.id).correlate(None).exists()
    rows = db.execute(active.with_only_columns(member.account_id, member.name, member.color).where(
        can_read,
    ).order_by(member.position, member.id)).all()
    if not rows:
        raise space_services.space_not_found()
    return [SpaceMemberResponse(account_id=account_id, name=name, color=color) for account_id, name, color in rows]


@router.post("", response_model=SpaceResponse, status_code=201)
def create_shared_space(body: SpaceInput, auth: CurrentAuth, db: DB):
    account, _ = account_services.lock_current_account(db, auth)
    space, member = space_services.create_space(db, account, body.name, kind="shared")
    space_services.record_creation(db, space, member)
    response = _response(space, account.id, member.id, 1)
    db.commit()
    return response


@router.patch("/{space_id}", response_model=SpaceResponse)
def rename_space(space_id: int, body: SpaceInput, auth: CurrentAuth, db: DB):
    account, _ = account_services.lock_current_account(db, auth)
    space, member = space_services.member_space(db, space_id, account.id)
    space_services.rename_space(db, space, member, body.name)
    response = _response(space, account.id, member.id, _member_count(db, space.id))
    db.commit()
    return response


@router.post("/{space_id}/invites", response_model=InviteResponse, status_code=201)
def invite(space_id: int, auth: CurrentAuth, db: DB):
    account, _ = account_services.lock_current_account(db, auth)
    space, member = space_services.member_space(db, space_id, account.id)
    code = space_services.create_invite(db, space, member)
    db.commit()
    return InviteResponse(code=code)


@router.post("/join", response_model=SpaceResponse)
def join(body: JoinInput, auth: CurrentAuth, db: DB):
    account, _ = account_services.lock_current_account(db, auth)
    space, member = space_services.join(db, account, body.code)
    response = _response(space, account.id, member.id, _member_count(db, space.id))
    db.commit()
    return response


@router.post("/{space_id}/leave", status_code=204)
@media.file_transaction()
def leave(space_id: int, auth: CurrentAuth, db: DB, request: Request):
    account, _ = account_services.lock_current_account(db, auth)
    space, member = space_services.member_space(db, space_id, account.id)
    hashes = space_services.leave(db, space, member)
    db.commit()
    if space_id == request.app.state.legacy_space_id and db.get(Space, space_id) is None:
        request.app.state.legacy_space_id = None
    for digest in hashes:
        media.delete_files_if_unused(db, digest)


@router.delete("/{space_id}/members/{member_id}", status_code=204)
def remove_member(space_id: int, member_id: int, body: RemoveInput, auth: CurrentAuth, db: DB, request: Request):
    account, _ = account_services.lock_current_account(db, auth)
    space, member = space_services.member_space(db, space_id, account.id)
    target = space_services.removal_target(db, space, member, member_id)
    account_services.confirm_key(account, body.auth_key, request.app.state.account_limits)
    space_services.remove(db, space, member, target)
    db.commit()



class ClaimInput(BaseModel):
    api_token: str
    member_id: int


@router.post("/claim-legacy", response_model=SpaceResponse)
def claim_legacy(body: ClaimInput, auth: CurrentAuth, db: DB):
    invalid = APIError(422, "legacy_claim_invalid", "Cannot claim this legacy member")
    token = configured_token()
    if not legacy_enabled() or not token or not compare_digest(token.encode(), body.api_token.encode()):
        raise invalid
    account, _ = account_services.lock_current_account(db, auth)
    space_id = legacy_id(db)
    if space_id is None or not 0 < body.member_id <= 2**31 - 1:
        raise invalid
    space = space_services.lock_space(db, space_id)
    member = db.scalar(select(HouseholdMember).where(
        HouseholdMember.id == body.member_id, HouseholdMember.space_id == space.id,
        HouseholdMember.archived_at.is_(None), HouseholdMember.account_id.is_(None),
    ).with_for_update())
    if member is None or db.scalar(space_services.active_members(space.id).where(
        HouseholdMember.account_id == account.id,
    ).with_for_update()) is not None:
        raise invalid
    from stock_manager.api import activity
    from stock_manager.api.models import utcnow

    member.account_id = account.id
    member.joined_at = utcnow()
    if space.remover_account_id is None:
        space.remover_account_id = account.id
    activity.record(
        db, member=member, entity_type="space", entity_id=space.id, action="space.claim_legacy",
        changes={}, operation_id=activity.new_operation_id(), space_id=space.id,
    )
    db.flush()
    result = _response(space, account.id, member.id, _member_count(db, space.id))
    db.commit()
    return result

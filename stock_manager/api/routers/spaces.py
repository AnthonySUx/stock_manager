"""Session-only space and membership endpoints."""

from typing import Annotated, Literal

from fastapi import APIRouter, Depends, Request
from pydantic import BaseModel, StringConstraints
from sqlalchemy import func, select
from sqlalchemy.orm import Session

from stock_manager.api import account_services, space_services
from stock_manager.api.auth import AuthContext, require_auth
from stock_manager.api.db import get_session
from stock_manager.api.models import HouseholdMember, Space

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
    member_count: int
    can_remove: bool


class InviteResponse(BaseModel):
    code: str


def _response(space: Space, account_id: int, member_count: int) -> SpaceResponse:
    return SpaceResponse(
        id=space.id, kind=space.kind, name=space.name, member_count=member_count,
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
    rows = db.execute(select(Space, counts.c.member_count).join(
        members, members.space_id == Space.id,
    ).join(counts, counts.c.space_id == Space.id).where(
        members.account_id == auth.account.id, members.archived_at.is_(None),
    ).order_by(Space.id))
    return [_response(space, auth.account.id, count) for space, count in rows]


@router.post("", response_model=SpaceResponse, status_code=201)
def create_shared_space(body: SpaceInput, auth: CurrentAuth, db: DB):
    account, _ = account_services.lock_current_account(db, auth)
    space, member = space_services.create_space(db, account, body.name, kind="shared")
    space_services.record_creation(db, space, member)
    response = _response(space, account.id, 1)
    db.commit()
    return response


@router.patch("/{space_id}", response_model=SpaceResponse)
def rename_space(space_id: int, body: SpaceInput, auth: CurrentAuth, db: DB):
    account, _ = account_services.lock_current_account(db, auth)
    space, member = space_services.member_space(db, space_id, account.id)
    space_services.rename_space(db, space, member, body.name)
    response = _response(space, account.id, _member_count(db, space.id))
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
    space = space_services.join(db, account, body.code)
    response = _response(space, account.id, _member_count(db, space.id))
    db.commit()
    return response


@router.post("/{space_id}/leave", status_code=204)
def leave(space_id: int, auth: CurrentAuth, db: DB):
    account, _ = account_services.lock_current_account(db, auth)
    space, member = space_services.member_space(db, space_id, account.id)
    space_services.leave(db, space, member)
    db.commit()


@router.delete("/{space_id}/members/{member_id}", status_code=204)
def remove_member(space_id: int, member_id: int, body: RemoveInput, auth: CurrentAuth, db: DB, request: Request):
    account, _ = account_services.lock_current_account(db, auth)
    space, member = space_services.member_space(db, space_id, account.id)
    target = space_services.removal_target(db, space, member, member_id)
    account_services.confirm_key(account, body.auth_key, request.app.state.account_limits)
    space_services.remove(db, space, member, target)
    db.commit()

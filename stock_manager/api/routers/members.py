"""Manage member profiles under the shared household token."""

from datetime import datetime
from threading import Lock
from typing import Annotated, Literal

from fastapi import APIRouter, Depends, Request, Response
from sqlalchemy import select
from pydantic import BaseModel, StringConstraints, field_validator, model_validator
from sqlalchemy.orm import Session

from stock_manager.api import activity
from stock_manager.api.idempotency import WriteRoute, retryable
from stock_manager.api.db import get_session
from stock_manager.api.errors import APIError
from stock_manager.api.members import (
    MEMBER_NAME_MAX_LENGTH, ActivityActor, check_member_name, get_active_member, hash_pin, next_member_position,
)
from stock_manager.api.models import HouseholdMember, utcnow
from stock_manager.api.schemas import SQLInteger

router = APIRouter(route_class=WriteRoute)
_profile_lock = Lock()

MemberName = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=MEMBER_NAME_MAX_LENGTH)]
MemberColor = Annotated[str, StringConstraints(max_length=7, pattern=r"^#[0-9A-Fa-f]{6}$")]
Pin = Annotated[str, StringConstraints(pattern=r"^[0-9]{4}$")]
DBSession = Annotated[Session, Depends(get_session)]


class MemberCreate(BaseModel):
    name: MemberName
    color: MemberColor


class MemberUpdate(BaseModel):
    name: MemberName | None = None
    color: MemberColor | None = None
    position: SQLInteger | None = None

    @field_validator("name", "color", "position")
    @classmethod
    def reject_null(cls, value):
        if value is None:
            raise ValueError("Omit the field to keep its current value")
        return value


class MemberSummary(BaseModel):
    id: int
    name: str
    color: str
    archived: bool

    model_config = {"from_attributes": True}


class MemberResponse(MemberSummary):
    position: int
    has_pin: bool
    created_at: datetime
    updated_at: datetime
    archived_at: datetime | None


class PinSet(BaseModel):
    pin: Pin
    current_pin: Pin | None = None


class PinClear(BaseModel):
    current_pin: Pin | None = None
    force: Literal[True] | None = None

    @model_validator(mode="after")
    def check_method(self):
        if (self.current_pin is None) == (self.force is None):
            raise ValueError("Supply either current_pin or force: true")
        return self


class PinVerify(BaseModel):
    pin: Pin


@router.get("", response_model=list[MemberResponse])
def list_members(db: DBSession, include_archived: bool = False):
    statement = select(HouseholdMember).order_by(HouseholdMember.position, HouseholdMember.id)
    if not include_archived:
        statement = statement.where(HouseholdMember.archived_at.is_(None))
    return db.scalars(statement).all()


@router.post("", response_model=MemberResponse, status_code=201)
@retryable
@activity.audited()
def create_member(actor: ActivityActor, data: MemberCreate, db: DBSession):
    if db.info.get("session_account_id") is not None:
        raise APIError(409, "member_managed_by_space", "Manage memberships through space endpoints")
    with _profile_lock:
        members = list(db.scalars(select(HouseholdMember).with_for_update()))
        check_member_name(members, data.name)
        position = next_member_position(members)
        member = HouseholdMember(
            name=data.name, color=data.color.upper(), position=position,
        )
        db.add(member)
        db.commit()
        db.refresh(member)
    return member


@router.patch("/{member_id}", response_model=MemberResponse)
@activity.audited()
def update_member(actor: ActivityActor, member_id: int, data: MemberUpdate, db: DBSession):
    with _profile_lock:
        changes = data.model_dump(exclude_unset=True)
        member = get_active_member(db, member_id, for_update=True)
        if (db.info.get("session_account_id") is not None and member.id != actor.member.id
                and changes.keys() & {"name", "color"}):
            raise APIError(403, "member_not_self", "Only the member can edit their name and color")
        if "name" in changes:
            members = list(db.scalars(select(HouseholdMember).with_for_update()))
            check_member_name(members, changes["name"], member_id)
        if "color" in changes:
            changes["color"] = changes["color"].upper()
        for field, value in changes.items():
            setattr(member, field, value)
        db.commit()
        db.refresh(member)
    return member


@router.post("/{member_id}/archive", response_model=MemberResponse)
@activity.audited(member="member.archive")
def archive_member(actor: ActivityActor, member_id: int, db: DBSession):
    if db.info.get("session_account_id") is not None:
        get_active_member(db, member_id)
        raise APIError(409, "member_managed_by_space", "Manage memberships through space endpoints")
    with _profile_lock:
        member = db.scalar(
            select(HouseholdMember).where(HouseholdMember.id == member_id)
            .with_for_update().execution_options(populate_existing=True),
        ) if 0 < member_id <= 2**63 - 1 else None
        if member is None:
            raise APIError(422, "member_invalid", "Member is unknown")
        if not member.archived:
            if member.account_id is not None:
                raise APIError(403, "removal_not_allowed", "Use confirmed space removal for linked members")
            member.archived_at = utcnow()
            db.commit()
            db.refresh(member)
    return member


@router.put("/{member_id}/pin", response_model=MemberResponse)
@activity.audited()
def set_pin(actor: ActivityActor, member_id: int, data: PinSet, request: Request, db: DBSession):
    if db.info.get("session_account_id") is not None:
        get_active_member(db, member_id)
        raise APIError(409, "member_managed_by_space", "Profile PINs apply to legacy mode")
    member = get_active_member(db, member_id, for_update=True)
    if member.has_pin:
        request.app.state.member_pin_attempts.verify(member, data.current_pin)
    member.pin_hash = hash_pin(data.pin)
    db.commit()
    db.refresh(member)
    return member


@router.delete("/{member_id}/pin", response_model=MemberResponse)
@activity.audited()
def clear_pin(actor: ActivityActor, member_id: int, data: PinClear, request: Request, db: DBSession):
    if db.info.get("session_account_id") is not None:
        get_active_member(db, member_id)
        raise APIError(409, "member_managed_by_space", "Profile PINs apply to legacy mode")
    member = get_active_member(db, member_id, for_update=True)
    attempts = request.app.state.member_pin_attempts
    if not member.has_pin:
        raise APIError(409, "pin_not_set", "Member has no PIN")
    if not data.force:
        attempts.verify(member, data.current_pin)
    member.pin_hash = None
    db.commit()
    attempts.clear(member_id)
    db.refresh(member)
    return member


@router.post("/{member_id}/verify-pin", status_code=204)
def verify_pin(member_id: int, data: PinVerify, request: Request, db: DBSession) -> Response:
    if db.info.get("session_account_id") is not None:
        get_active_member(db, member_id)
        raise APIError(409, "member_managed_by_space", "Profile PINs apply to legacy mode")
    member = get_active_member(db, member_id, for_update=True)
    request.app.state.member_pin_attempts.verify(member, data.pin)
    return Response(status_code=204)

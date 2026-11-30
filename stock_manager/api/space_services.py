"""Space membership, ownership transfer, and invitation lifecycle."""

import hmac
import secrets
from datetime import timedelta
from itertools import count

from sqlalchemy import delete, select, update
from sqlalchemy.orm import Session

from stock_manager.api import activity
from stock_manager.api.auth import auth_secret
from stock_manager.api.errors import APIError
from stock_manager.api.members import MEMBER_NAME_MAX_LENGTH, member_name_key
from stock_manager.api.models import Account, HouseholdMember, Space, SpaceInvite, utcnow

DEFAULT_MEMBER_COLOR = "#007AFF"
INVITE_ALPHABET = "23456789ABCDEFGHJKLMNPQRSTUVWXYZ"


def space_not_found() -> APIError:
    return APIError(404, "space_not_found", "Space not found")


def personal_space_locked() -> APIError:
    return APIError(409, "personal_space_locked", "This action requires a shared space")


def invite_invalid() -> APIError:
    return APIError(422, "invite_invalid", "Invalid, expired or used invitation")


def active_members(space_id: int):
    return select(HouseholdMember).where(
        HouseholdMember.space_id == space_id,
        HouseholdMember.account_id.is_not(None),
        HouseholdMember.archived_at.is_(None),
    )


def lock_space(db: Session, space_id: int) -> Space:
    if not 0 < space_id <= 2**31 - 1:
        raise space_not_found()
    if db.get_bind().dialect.name == "sqlite":
        db.execute(update(Space).where(Space.id == space_id).values(id=Space.id))
    space = db.scalar(select(Space).where(Space.id == space_id).with_for_update().execution_options(populate_existing=True))
    if space is None:
        raise space_not_found()
    return space


def member_space(db: Session, space_id: int, account_id: int) -> tuple[Space, HouseholdMember]:
    space = lock_space(db, space_id)
    member = db.scalar(active_members(space.id).where(HouseholdMember.account_id == account_id).with_for_update())
    if member is None:
        raise space_not_found()
    return space, member


def _available_member_name(members: list[HouseholdMember], preferred: str) -> str:
    used = {member_name_key(member.name) for member in members if not member.archived}
    if member_name_key(preferred) not in used:
        return preferred

    for number in count(2):
        suffix = f"（{number}）"
        name = preferred[:MEMBER_NAME_MAX_LENGTH - len(suffix)] + suffix
        if member_name_key(name) not in used:
            return name


def _add_member(db: Session, space: Space, account: Account) -> HouseholdMember:
    members = list(db.scalars(select(HouseholdMember).where(HouseholdMember.space_id == space.id).with_for_update()))
    member = HouseholdMember(
        space_id=space.id, account_id=account.id, joined_at=utcnow(),
        name=_available_member_name(members, account.display_name), color=DEFAULT_MEMBER_COLOR,
        position=max((row.position for row in members), default=-1) + 1,
    )
    db.add(member)
    db.flush()
    return member


def create_space(db: Session, account: Account, name: str, *, kind: str) -> tuple[Space, HouseholdMember]:
    space = Space(
        kind=kind, name=name, created_by_account_id=account.id,
        remover_account_id=account.id if kind == "shared" else None,
    )
    db.add(space)
    db.flush()
    return space, _add_member(db, space, account)


def _record(db: Session, space: Space, member: HouseholdMember, action: str, **changes) -> None:
    activity.record(
        db, member=member, entity_type="space", entity_id=space.id, action=f"space.{action}",
        changes=changes, operation_id=activity.new_operation_id(),
    )


def record_creation(db: Session, space: Space, member: HouseholdMember) -> None:
    _record(db, space, member, "create")


def rename_space(db: Session, space: Space, member: HouseholdMember, name: str) -> None:
    space.name = name
    _record(db, space, member, "rename")


def _invite_hash(code: str) -> str:
    return hmac.digest(auth_secret(), code.encode("ascii"), "sha256").hex()


def create_invite(db: Session, space: Space, member: HouseholdMember) -> str:
    if space.kind != "shared":
        raise personal_space_locked()
    code = "".join(secrets.choice(INVITE_ALPHABET) for _ in range(8))
    db.add(SpaceInvite(space_id=space.id, code_hash=_invite_hash(code), expires_at=utcnow() + timedelta(days=7)))
    _record(db, space, member, "invite_create")
    return code


def join(db: Session, account: Account, raw_code: str) -> Space:
    code = raw_code.strip().upper()
    if len(code) != 8 or not all(char in INVITE_ALPHABET for char in code):
        raise invite_invalid()
    digest = _invite_hash(code)
    space_id = db.scalar(select(SpaceInvite.space_id).where(SpaceInvite.code_hash == digest))
    if space_id is None:
        raise invite_invalid()
    try:
        space = lock_space(db, space_id)
    except APIError as exc:
        if exc.code != "space_not_found":
            raise
        raise invite_invalid() from None
    invite = db.scalar(select(SpaceInvite).where(
        SpaceInvite.code_hash == digest, SpaceInvite.used_at.is_(None), SpaceInvite.expires_at > utcnow(),
    ).with_for_update())
    if invite is None:
        raise invite_invalid()
    if space.kind != "shared":
        raise personal_space_locked()
    if db.scalar(active_members(space.id).where(HouseholdMember.account_id == account.id).with_for_update()):
        raise APIError(409, "already_member", "Account already belongs to this space")
    member = _add_member(db, space, account)
    invite.used_at = utcnow()
    _record(db, space, member, "join")
    return space


def delete_space(db: Session, space: Space) -> None:
    """Delete a space and its dependent memberships and invitations."""
    # Explicit deletion also covers SQLite connections without FK enforcement.
    db.flush()
    db.execute(delete(SpaceInvite).where(SpaceInvite.space_id == space.id))
    db.execute(delete(HouseholdMember).where(HouseholdMember.space_id == space.id))
    db.delete(space)
    db.flush()


def _archive(member: HouseholdMember) -> None:
    member.archived_at = utcnow()
    member.account_id = None


def leave(db: Session, space: Space, member: HouseholdMember) -> None:
    if space.kind != "shared":
        raise personal_space_locked()
    account_id = member.account_id
    _archive(member)
    _record(db, space, member, "leave")
    db.flush()
    successor = db.scalar(active_members(space.id).order_by(
        HouseholdMember.joined_at, HouseholdMember.id,
    ).limit(1).with_for_update())
    if successor is None:
        if space.legacy:
            space.remover_account_id = None
        else:
            delete_space(db, space)
    elif space.remover_account_id == account_id:
        space.remover_account_id = successor.account_id


def removal_target(db: Session, space: Space, actor: HouseholdMember, member_id: int) -> HouseholdMember:
    if space.kind != "shared":
        raise personal_space_locked()
    if space.remover_account_id != actor.account_id or member_id == actor.id:
        raise APIError(403, "removal_not_allowed", "This member cannot remove the requested member")
    target = None
    if 0 < member_id <= 2**31 - 1:
        target = db.scalar(active_members(space.id).where(HouseholdMember.id == member_id).with_for_update())
    if target is None:
        raise space_not_found()
    return target


def remove(db: Session, space: Space, actor: HouseholdMember, target: HouseholdMember) -> None:
    _archive(target)
    _record(db, space, actor, "remove", member_id=target.id)


def remove_account_spaces(db: Session, account: Account) -> None:
    memberships = db.execute(
        select(Space.id, Space.kind).join(HouseholdMember, HouseholdMember.space_id == Space.id)
        .where(HouseholdMember.account_id == account.id, HouseholdMember.archived_at.is_(None))
        .order_by(Space.id)
    ).all()
    for space_id, kind in memberships:
        if kind == "shared":
            space, member = member_space(db, space_id, account.id)
            leave(db, space, member)
    for space_id, kind in memberships:
        if kind == "personal":
            delete_space(db, lock_space(db, space_id))
